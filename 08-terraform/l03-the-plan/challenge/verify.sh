#!/usr/bin/env bash
# l03 verify: runs work/plan-gate against real plans and checks its decisions.
# It applies fixtures/sandbox in a temporary directory, then makes one saved plan per
# scenario (updates, creates, deletes, replacements for different reasons, too many
# changes, a destroy plan), converts each with `terraform show -json`, runs
#     work/plan-gate POLICY_JSON PLAN_JSON
# and compares stdout and the exit code with what the contract in README.md requires.
# It also checks that bad input exits 2.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform
require_cmd jq
GATE="$DRILL_DIR/work/plan-gate"
[ -e "$GATE" ] || fail "work/plan-gate does not exist. Run ./setup.sh, then write it."
[ -x "$GATE" ] || fail "work/plan-gate is not executable (chmod +x work/plan-gate)."

_cache_base=${TF_PLUGIN_CACHE_DIR:-$HOME/.terraform.d/plugin-cache}
if [ -d "$_cache_base" ]; then
    export TF_PLUGIN_CACHE_DIR="$_cache_base/course-m08-l03"
    mkdir -p "$TF_PLUGIN_CACHE_DIR"
fi
export TF_IN_AUTOMATION=1 TF_INPUT=0
tf_init() { # tf_init DIR LOG: 0 ok, 1 config problem; exits 2 when the registry is unreachable
    terraform -chdir="$1" init -input=false -no-color >"$2" 2>&1 && return 0
    if ! grep -qE 'does not have a provider named|no available releases match' "$2" \
        && grep -qE 'Failed to query available provider packages|Failed to install provider|could not connect|no such host|dial tcp|i/o timeout|TLS handshake' "$2"; then
        unrunnable "terraform init could not download providers from registry.terraform.io. Check network access: $(grep -m1 -oE '(could not connect|no such host|dial tcp|i/o timeout|TLS handshake)[^"]*' "$2")"
    fi
    return 1
}

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
sb="$tmp/sandbox"; mkdir -p "$sb"
cp "$DRILL_DIR/fixtures/sandbox/main.tf" "$sb/"
tf_init "$sb" "$tmp/init.log" || { tail -10 "$tmp/init.log" >&2; unrunnable "terraform init failed for the fixture configuration."; }
base_vars="$DRILL_DIR/fixtures/sandbox/base.tfvars"
terraform -chdir="$sb" apply -auto-approve -input=false -no-color -var-file="$base_vars" >"$tmp/apply.log" 2>&1 \
    || { tail -10 "$tmp/apply.log" >&2; unrunnable "could not apply the fixture configuration."; }
cp "$sb/terraform.tfstate" "$tmp/base.tfstate"

policy="$tmp/policy.json"
printf '{"max_changes": 5, "no_replace_types": ["random_password"]}\n' >"$policy"
strict="$tmp/strict.json"
printf '{"max_changes": 1, "no_replace_types": ["random_password", "random_id"]}\n' >"$strict"

# make_plan NAME [terraform plan args...]: restores the applied state, plans, writes $tmp/NAME.json
make_plan() {
    local name=$1; shift
    cp "$tmp/base.tfstate" "$sb/terraform.tfstate"
    if [ "${PRE_TAINT:-}" ]; then
        terraform -chdir="$sb" taint -no-color "$PRE_TAINT" >/dev/null 2>&1 || unrunnable "terraform taint failed while building scenario $name."
    fi
    terraform -chdir="$sb" plan -input=false -no-color -lock=false -out="$tmp/$name.bin" "$@" >"$tmp/$name.plan.log" 2>&1 \
        || { tail -10 "$tmp/$name.plan.log" >&2; unrunnable "could not build the plan for scenario $name."; }
    terraform -chdir="$sb" show -json "$tmp/$name.bin" >"$tmp/$name.json" 2>/dev/null \
        || unrunnable "terraform show -json failed for scenario $name."
}
vars() { # vars NAME HCL: writes a tfvars file
    printf '%s\n' "$2" >"$tmp/$1.tfvars"; echo "-var-file=$tmp/$1.tfvars"
}

ITEMS3='items = {
  network = { value = "v1", protected = true }
  cache   = { value = "v1" }
  queue   = { value = "v1" }
}'

# check NAME POLICY WANT_RC WANT_STDOUT
check() {
    local name=$1 pol=$2 want_rc=$3 want=$4 got rc
    got=$("$GATE" "$pol" "$tmp/$name.json" 2>"$tmp/$name.stderr"); rc=$?
    if [ "$got" != "$want" ] || [ $rc -ne "$want_rc" ]; then
        info "scenario: $name ($(basename "$pol"))"
        info "want (exit $want_rc):"; while IFS= read -r l; do info "  $l"; done <<<"$want"
        info "got  (exit $rc):";      while IFS= read -r l; do info "  $l"; done <<<"$got"
        [ -s "$tmp/$name.stderr" ] && info "stderr: $(head -3 "$tmp/$name.stderr" | tr '\n' ' ')"
        fail "plan-gate's decision for scenario '$name' is wrong. Look at the plan: terraform show -json of the same kind of change in work/sandbox."
    fi
    info "ok: $name"
}

# 1. nothing to do
make_plan noop "$(vars noop "$ITEMS3")"
check noop "$policy" 0 'RESULT: PASS changes=0'

# 2. routine: one update, one create
make_plan routine "$(vars routine 'items = {
  network = { value = "v1", protected = true }
  cache   = { value = "v2" }
  queue   = { value = "v1" }
  search  = { value = "v1" }
}')"
check routine "$policy" 0 'CHANGE update terraform_data.item["cache"]
CHANGE create terraform_data.item["search"]
RESULT: PASS changes=2'

# 3. two deletes, one of them protected
make_plan deletes "$(vars deletes 'items = {
  cache = { value = "v1" }
}')"
check deletes "$policy" 1 'CHANGE delete terraform_data.item["network"] delete_because_each_key
CHANGE delete terraform_data.item["queue"] delete_because_each_key
VIOLATION DELETE_PROTECTED terraform_data.item["network"]
RESULT: FAIL violations=1'

# 4. a forbidden replacement of an unprotected resource
make_plan pwlen "$(vars pwlen "$ITEMS3
db_password_length = 32")"
check pwlen "$policy" 1 'CHANGE replace random_password.db replace_because_cannot_update
VIOLATION REPLACE_FORBIDDEN random_password.db
RESULT: FAIL violations=1'

# 5. rotating a protected token: replacement of a protected resource
make_plan rotate "$(vars rotate "$ITEMS3
token_rotation = \"2\"")"
check rotate "$policy" 1 'CHANGE replace random_id.token replace_because_cannot_update
VIOLATION DELETE_PROTECTED random_id.token
RESULT: FAIL violations=1'
check rotate "$strict" 1 'CHANGE replace random_id.token replace_because_cannot_update
VIOLATION DELETE_PROTECTED random_id.token
VIOLATION REPLACE_FORBIDDEN random_id.token
RESULT: FAIL violations=2'

# 6. too many changes (count = 7)
make_plan workers "$(vars workers "$ITEMS3
workers = 7")"
check workers "$policy" 1 'CHANGE create terraform_data.worker[0]
CHANGE create terraform_data.worker[1]
CHANGE create terraform_data.worker[2]
CHANGE create terraform_data.worker[3]
CHANGE create terraform_data.worker[4]
CHANGE create terraform_data.worker[5]
CHANGE create terraform_data.worker[6]
VIOLATION TOO_MANY_CHANGES 7/5
RESULT: FAIL violations=1'

# 7. replacement asked for on the command line
make_plan byrequest "$(vars byrequest "$ITEMS3")" '-replace=terraform_data.item["network"]' '-replace=terraform_data.item["cache"]'
check byrequest "$policy" 1 'CHANGE replace terraform_data.item["cache"] replace_by_request
CHANGE replace terraform_data.item["network"] replace_by_request
VIOLATION DELETE_PROTECTED terraform_data.item["network"]
RESULT: FAIL violations=1'
check byrequest "$strict" 1 'CHANGE replace terraform_data.item["cache"] replace_by_request
CHANGE replace terraform_data.item["network"] replace_by_request
VIOLATION DELETE_PROTECTED terraform_data.item["network"]
VIOLATION TOO_MANY_CHANGES 2/1
RESULT: FAIL violations=2'

# 8. a tainted resource
PRE_TAINT='terraform_data.item["queue"]' make_plan tainted "$(vars tainted "$ITEMS3")"
check tainted "$policy" 0 'CHANGE replace terraform_data.item["queue"] replace_because_tainted
RESULT: PASS changes=1'

# 9. a destroy plan
make_plan destroy "$(vars destroy "$ITEMS3")" -destroy
check destroy "$policy" 1 'CHANGE delete random_id.token
CHANGE delete random_password.db
CHANGE delete terraform_data.item["cache"]
CHANGE delete terraform_data.item["network"]
CHANGE delete terraform_data.item["queue"]
VIOLATION DELETE_PROTECTED random_id.token
VIOLATION DELETE_PROTECTED terraform_data.item["network"]
RESULT: FAIL violations=2'

# 10. bad input must exit 2, not 0 or 1
"$GATE" "$policy" "$tmp/does-not-exist.json" >/dev/null 2>&1; rc=$?
[ $rc -eq 2 ] || fail "plan-gate with a plan file that doesn't exist exited $rc; want 2."
echo 'this is not json' >"$tmp/garbage.json"
"$GATE" "$policy" "$tmp/garbage.json" >/dev/null 2>&1; rc=$?
[ $rc -eq 2 ] || fail "plan-gate with a file that isn't JSON exited $rc; want 2."
cp "$tmp/base.tfstate" "$sb/terraform.tfstate"
terraform -chdir="$sb" show -json >"$tmp/state.json" 2>/dev/null
"$GATE" "$policy" "$tmp/state.json" >/dev/null 2>&1; rc=$?
[ $rc -eq 2 ] || fail "plan-gate given 'terraform show -json' of the STATE (not a plan) exited $rc; want 2."
"$GATE" "$tmp/noop.json" >/dev/null 2>&1; rc=$?
[ $rc -eq 2 ] || fail "plan-gate with one argument exited $rc; want 2 (usage error)."
info "ok: bad input exits 2"

pass "plan-gate makes the right call on every scenario"
