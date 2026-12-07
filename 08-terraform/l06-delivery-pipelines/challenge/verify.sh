#!/usr/bin/env bash
# l06 verify: drives work/pipeline.sh through five scenarios, each in a fresh copy
# of work/ with no state: a clean promotion, drift, a stale saved plan, an
# environment whose apply fails, and a concurrent run. Every line the pipeline
# prints is searched for the API token and the database passwords.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform
require_cmd jq
require_cmd flock "It comes with util-linux."
WORK="$DRILL_DIR/work"
[ -f "$WORK/pipeline.sh" ] || fail "work/pipeline.sh is missing. Run ./setup.sh first."
[ "$(id -u)" -ne 0 ] || unrunnable "run verify.sh as a normal user; the failing-environment scenario relies on file permissions, which root ignores."

tmp=$(mktemp -d)
cleanup() { chmod -R u+w "$tmp" 2>/dev/null; rm -rf "$tmp"; }
trap cleanup EXIT
export TF_PLUGIN_CACHE_DIR="$tmp/plugin-cache"; mkdir -p "$TF_PLUGIN_CACHE_DIR"
export API_TOKEN="tok-$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
ENVS="dev stage prod"

# fresh <name>: a copy of work/ without state, plans or provider directories.
fresh() {
    local d="$tmp/$1"
    mkdir -p "$d"
    (cd "$WORK" && tar cf - --exclude='.terraform' --exclude='terraform.tfstate*' \
        --exclude='tfplan' --exclude='*.tfplan' --exclude='out' --exclude='.pipeline.lock' \
        --exclude='.terraform.lock.hcl' .) | (cd "$d" && tar xf -)
    echo "$d"
}
# run <copy> <log> <args...>: runs the pipeline, appends everything it prints to <log>, sets $rc.
run() {
    local d=$1 log=$2; shift 2
    ( cd "$tmp" && timeout 600 bash "$d/pipeline.sh" "$@" ) >>"$log" 2>&1
    rc=$?
}
markers() { grep -oE '^(PLANNED|APPLIED|STALE|FAILED|DRIFT|CLEAN) (dev|stage|prod)|^LOCKED' "$1" | tr '\n' ' ' | sed 's/ $//'; }
has() { grep -qE "^$2( |$)" "$1"; }
state_sum() { sha256sum "$1/envs/$2/terraform.tfstate" 2>/dev/null | cut -d' ' -f1; }
resources_in_state() { jq '[.resources[]?] | length' "$1/envs/$2/terraform.tfstate" 2>/dev/null || echo 0; }

# no_leak <copy> <log>: neither the token nor any database password in <log>.
no_leak() {
    local d=$1 log=$2 pw
    grep -qF -- "$API_TOKEN" "$log" && fail "the API token appears in the pipeline output ($(basename "$log")). Nothing the pipeline prints may contain it."
    for e in $ENVS; do
        [ -f "$d/envs/$e/terraform.tfstate" ] || continue
        for pw in $(jq -r '.resources[]? | select(.type == "random_password") | .instances[].attributes.result' "$d/envs/$e/terraform.tfstate"); do
            grep -qF -- "$pw" "$log" && fail "the $e database password appears in the pipeline output ($(basename "$log"))."
        done
    done
    return 0
}

# Registry probe, so a network problem is NOT RUNNABLE rather than a FAIL.
probe=$(fresh probe)
terraform -chdir="$probe/envs/dev" init -input=false -no-color >"$tmp/probe.log" 2>&1 \
    || unrunnable "terraform init could not install hashicorp/local and hashicorp/random: $(grep -m1 -i error "$tmp/probe.log")"

# ------------------------------------------------------- 1. clean run ------
d=$(fresh clean); log="$tmp/clean.log"
run "$d" "$log" plan
[ "$rc" -eq 0 ] || { tail -15 "$log" >&2; fail "[clean] 'pipeline.sh plan' exited $rc on a fresh checkout; expected 0."; }
for e in $ENVS; do
    has "$log" "PLANNED $e" || fail "[clean] no 'PLANNED $e' line after plan."
    [ -f "$d/envs/$e/tfplan" ] || fail "[clean] envs/$e/tfplan does not exist after plan."
    [ "$(resources_in_state "$d" "$e")" -eq 0 ] || fail "[clean] 'plan' changed the state of $e. Planning must not apply."
done
run "$d" "$log" apply
[ "$rc" -eq 0 ] || { tail -15 "$log" >&2; fail "[clean] 'pipeline.sh apply' exited $rc; expected 0."; }
order=$(grep -oE '^APPLIED (dev|stage|prod)' "$log" | awk '{print $2}' | tr '\n' ' ')
[ "$order" = "dev stage prod " ] || fail "[clean] expected 'APPLIED dev', 'APPLIED stage', 'APPLIED prod' in that order; got: $order"
for e in $ENVS; do
    grep -qx "env=$e" "$d/envs/$e/out/app.conf" 2>/dev/null || fail "[clean] envs/$e/out/app.conf is missing or wrong after apply."
    grep -qx "API_TOKEN=$API_TOKEN" "$d/envs/$e/out/secret.env" 2>/dev/null \
        || fail "[clean] envs/$e/out/secret.env does not carry the API token from \$API_TOKEN; the app still needs it."
    pw=$(jq -r '.resources[]? | select(.type == "random_password") | .instances[0].attributes.result' "$d/envs/$e/terraform.tfstate")
    [ -n "$pw" ] && grep -qx "DB_PASSWORD=$pw" "$d/envs/$e/out/secret.env" \
        || fail "[clean] envs/$e/out/secret.env does not hold the database password from state; keep the app module's secrets."
done
run "$d" "$log" drift
[ "$rc" -eq 0 ] || { tail -15 "$log" >&2; fail "[clean] 'pipeline.sh drift' right after a clean apply exited $rc; expected 0."; }
no_leak "$d" "$log"
info "[clean] ok: $(markers "$log")"

# ------------------------------------------------------------ 2. drift ------
log="$tmp/drift.log"
printf 'env=stage\nreplicas=50\n' >"$d/envs/stage/out/app.conf"
before="$(state_sum "$d" dev) $(state_sum "$d" stage) $(state_sum "$d" prod)"
run "$d" "$log" drift
[ "$rc" -eq 2 ] || { tail -15 "$log" >&2; fail "[drift] stage's config file was changed by hand, 'pipeline.sh drift' exited $rc; expected 2."; }
has "$log" "DRIFT stage" || fail "[drift] no 'DRIFT stage' line."
has "$log" "DRIFT dev" && fail "[drift] reported drift in dev, which was not touched."
has "$log" "DRIFT prod" && fail "[drift] reported drift in prod, which was not touched."
after="$(state_sum "$d" dev) $(state_sum "$d" stage) $(state_sum "$d" prod)"
[ "$before" = "$after" ] || fail "[drift] the drift check changed state. Detection must not write state or fix anything."
grep -q 'replicas=50' "$d/envs/stage/out/app.conf" || fail "[drift] the drift check put the file back. Detection only reports; correcting is a reviewed apply."
no_leak "$d" "$log"
info "[drift] ok: $(markers "$log")"

# ------------------------------------------------------- 3. stale plan ------
d=$(fresh stale); log="$tmp/stale.log"
run "$d" "$log" plan
[ "$rc" -eq 0 ] || { tail -15 "$log" >&2; fail "[stale] 'pipeline.sh plan' exited $rc."; }
# Someone applies stage by hand after the plan was saved.
TF_VAR_api_token="$API_TOKEN" terraform -chdir="$d/envs/stage" apply -input=false -auto-approve -no-color >"$tmp/oob.log" 2>&1 \
    || fail "[stale] could not make the out-of-band change to stage: $(tail -3 "$tmp/oob.log")"
stage_before=$(state_sum "$d" stage)
run "$d" "$log" apply
[ "$rc" -eq 1 ] || { tail -15 "$log" >&2; fail "[stale] stage's saved plan was stale, 'pipeline.sh apply' exited $rc; expected 1."; }
has "$log" "STALE stage" || fail "[stale] no 'STALE stage' line. Report a stale plan differently from other failures."
has "$log" "APPLIED stage" && fail "[stale] stage was reported as applied from a stale plan."
has "$log" "APPLIED prod" && fail "[stale] prod was applied after stage failed."
[ "$(state_sum "$d" stage)" = "$stage_before" ] || fail "[stale] stage's state changed: the pipeline applied something other than the reviewed plan."
[ "$(resources_in_state "$d" prod)" -eq 0 ] || fail "[stale] prod has resources: the pipeline did not stop at stage."
no_leak "$d" "$log"
info "[stale] ok: $(markers "$log")"

# ------------------------------------------------- 4. failing environment ---
d=$(fresh failing); log="$tmp/failing.log"
run "$d" "$log" plan
[ "$rc" -eq 0 ] || { tail -15 "$log" >&2; fail "[failing] 'pipeline.sh plan' exited $rc."; }
mkdir -p "$d/envs/stage/out"; chmod 0555 "$d/envs/stage/out"   # stage's apply will fail to write
run "$d" "$log" apply
chmod 0755 "$d/envs/stage/out"
[ "$rc" -eq 1 ] || { tail -15 "$log" >&2; fail "[failing] stage's apply could not write its files, 'pipeline.sh apply' exited $rc; expected 1."; }
has "$log" "APPLIED dev" || fail "[failing] dev should have been applied before stage failed."
has "$log" "FAILED stage" || fail "[failing] no 'FAILED stage' line."
has "$log" "APPLIED prod" && fail "[failing] prod was applied after stage failed."
[ "$(resources_in_state "$d" prod)" -eq 0 ] || fail "[failing] prod has resources: the pipeline did not stop at stage."
no_leak "$d" "$log"
info "[failing] ok: $(markers "$log")"

# ------------------------------------------------------ 5. concurrent run ---
d=$(fresh locked); log="$tmp/locked.log"
flock "$d/.pipeline.lock" sleep 60 & holder=$!
sleep 1
run "$d" "$log" plan
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
[ "$rc" -eq 1 ] || fail "[locked] another run held work/.pipeline.lock, 'pipeline.sh plan' exited $rc; expected 1 (and promptly)."
grep -qE "^LOCKED" "$log" || fail "[locked] no 'LOCKED' line."
for e in $ENVS; do
    [ -f "$d/envs/$e/tfplan" ] && fail "[locked] envs/$e/tfplan was written while another run held the lock."
done
no_leak "$d" "$log"
info "[locked] ok: $(markers "$log")"

pass "saved plans, ordered promotion, stale-plan refusal, stop on failure, drift detection, one run at a time, no secrets in the log"
