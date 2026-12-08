#!/usr/bin/env bash
# l09 verify: grades work/ from the outside.
#   1. No API token in plain text anywhere under work/, and vault-encrypted content exists.
#   2. From empty namespaces, for each inventory (dev, then prod): the playbook succeeds,
#      a second run changes nothing, the cluster holds what that environment should have,
#      and a --check --diff run afterwards reports no changes.
#   3. ansible-lint passes, if ansible-lint is installed (skipped otherwise).
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/tools.sh"
require_kube
need_ansible
WORK="$DRILL_DIR/work"
[ -f "$WORK/site.yml" ] || fail "work/site.yml is missing. Run ./setup.sh first."
[ -s "$WORK/.vault-pass" ] || fail "work/.vault-pass is missing or empty. Run ./teardown.sh and ./setup.sh for a fresh copy."

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# What each environment must end up with.
declare -A REPLICAS=([dev]=1 [prod]=3)
declare -A TOKEN=([dev]=dev-tok-4f9c2a7e1b [prod]=prod-tok-8d31e6b05a)
declare -A LOGLEVEL=([dev]=debug [prod]=info)
declare -A BANNER=([dev]="dev sandbox, data is wiped nightly" [prod]="production: changes need a ticket")

# ------------------------------------------------------- 1. secrets at rest ---
for e in dev prod; do
    hits=$(grep -rlF --exclude-dir=.git -- "${TOKEN[$e]}" "$WORK" 2>/dev/null | sed "s|^$WORK/|work/|")
    [ -z "$hits" ] || fail "the $e API token is in plain text in: $(echo "$hits" | tr '\n' ' ')- anyone who can read the repo can read it."
done
grep -rqF --exclude-dir=.git '$ANSIBLE_VAULT;' "$WORK" 2>/dev/null \
    || fail "nothing under work/ is encrypted with ansible-vault (no \$ANSIBLE_VAULT header found)."
info "[secrets] no plain-text token; vault-encrypted content present"

# ----------------------------------------------------------- 2. playbook ------
export ANSIBLE_CONFIG="$WORK/ansible.cfg" ANSIBLE_NOCOLOR=1 ANSIBLE_FORCE_COLOR=0 \
       ANSIBLE_STDOUT_CALLBACK=default ANSIBLE_RETRY_FILES_ENABLED=0 ANSIBLE_LOAD_CALLBACK_PLUGINS=0

# play <env> <log> [args...]: runs site.yml against inventories/<env>; sets $rc.
play() {
    local env=$1 log=$2; shift 2
    ( cd "$WORK" && timeout 600 ansible-playbook -i "inventories/$env" site.yml \
        --vault-password-file "$WORK/.vault-pass" -e "kube_context=$DRILL_KUBE_CONTEXT" "$@" ) >"$log" 2>&1
    rc=$?
}
# Total changed= over the PLAY RECAP lines.
changed_count() { awk '/ : ok=/{for(i=1;i<=NF;i++) if($i ~ /^changed=/){split($i,a,"="); s+=a[2]}} END{print s+0}' "$1"; }
recap_seen() { grep -q ' : ok=' "$1"; }
changed_tasks() { awk '/^TASK \[/{t=$0} /^changed: /{print "    " t}' "$1" | sort -u; }
show_tail() { echo "---- last lines of the playbook output ----" >&2; tail -25 "$1" >&2; echo "----" >&2; }

info "[cluster] deleting m08-l09-dev and m08-l09-prod so the first run starts from nothing"
kc delete namespace m08-l09-dev m08-l09-prod --ignore-not-found --wait=true --timeout=180s >/dev/null 2>&1 \
    || unrunnable "could not delete the old m08-l09-dev / m08-l09-prod namespaces (stuck terminating?)."

check_state() {
    local e=$1 ns="m08-l09-$1" got want
    kc get namespace "$ns" >/dev/null 2>&1 || fail "[$e] namespace $ns does not exist after the playbook ran."
    for l in team=web "env=$e"; do
        got=$(kc get namespace "$ns" -o jsonpath="{.metadata.labels.${l%%=*}}")
        [ "$got" = "${l#*=}" ] || fail "[$e] namespace $ns should have label $l, has '${l%%=*}=$got'."
    done
    got=$(kc -n "$ns" get deploy web -o jsonpath='{.spec.replicas}' 2>/dev/null)
    [ "$got" = "${REPLICAS[$e]}" ] || fail "[$e] deployment web asks for ${got:-no} replicas; the $e inventory says ${REPLICAS[$e]}."
    wait_for 90 check_k8s_ready "$ns" web "${REPLICAS[$e]}" \
        || fail "[$e] deployment web does not have ${REPLICAS[$e]} ready replicas."
    for k in APP_ENV APP_LOG_LEVEL APP_BANNER; do
        got=$(kc -n "$ns" get configmap web-config -o jsonpath="{.data.$k}" 2>/dev/null)
        case $k in APP_ENV) want=$e ;; APP_LOG_LEVEL) want=${LOGLEVEL[$e]} ;; APP_BANNER) want=${BANNER[$e]} ;; esac
        [ "$got" = "$want" ] || fail "[$e] configmap web-config has $k='$got', expected '$want'."
    done
    got=$(kc -n "$ns" get secret web-secrets -o jsonpath='{.data.API_TOKEN}' 2>/dev/null | base64 -d 2>/dev/null)
    [ "$got" = "${TOKEN[$e]}" ] || fail "[$e] secret web-secrets does not hold the $e API token in key API_TOKEN."
    got=$(kc -n "$ns" get service web -o jsonpath='{.spec.ports[0].port}' 2>/dev/null)
    [ "$got" = "80" ] || fail "[$e] service web is missing or does not listen on port 80."
}

for e in dev prod; do
    log1="$tmp/$e-run1.log"; log2="$tmp/$e-run2.log"; log3="$tmp/$e-check.log"

    play "$e" "$log1"
    [ "$rc" -eq 0 ] || { show_tail "$log1"; fail "[$e] the first run against empty namespaces failed (exit $rc)."; }
    check_state "$e"

    play "$e" "$log2"
    [ "$rc" -eq 0 ] || { show_tail "$log2"; fail "[$e] the second run failed (exit $rc)."; }
    recap_seen "$log2" || { show_tail "$log2"; fail "[$e] no PLAY RECAP in the second run's output."; }
    n=$(changed_count "$log2")
    [ "$n" -eq 0 ] || fail "[$e] the second run, with nothing to do, reported changed=$n. Tasks that reported a change:
$(changed_tasks "$log2")"
    check_state "$e"

    play "$e" "$log3" --check --diff
    [ "$rc" -eq 0 ] || { show_tail "$log3"; fail "[$e] 'ansible-playbook --check --diff' after the apply failed (exit $rc)."; }
    n=$(changed_count "$log3")
    [ "$n" -eq 0 ] || fail "[$e] '--check --diff' right after an apply predicts changed=$n. Tasks:
$(changed_tasks "$log3")"
    info "[$e] first run ok, second run changed=0, cluster state correct, --check --diff clean"
done

# ------------------------------------------------------------- 3. lint -------
if command -v ansible-lint >/dev/null 2>&1; then
    # XDG_CONFIG_HOME: ignore any personal yamllint config, so the grade is the same everywhere.
    ( cd "$WORK" && XDG_CONFIG_HOME="$tmp/xdg" ANSIBLE_VAULT_PASSWORD_FILE="$WORK/.vault-pass" timeout 300 ansible-lint --nocolor ) >"$tmp/lint.log" 2>&1 \
        || { tail -30 "$tmp/lint.log" >&2; fail "[lint] ansible-lint reports problems (run it in work/ to see them all)."; }
    info "[lint] ansible-lint passed"
else
    info "[lint] ansible-lint not installed; skipped (optional: ./tools.sh --with-lint)"
fi

pass "idempotent on a second run, right replicas and config per environment, secrets vaulted, check mode clean"
