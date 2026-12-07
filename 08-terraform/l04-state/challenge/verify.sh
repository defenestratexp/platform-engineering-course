#!/usr/bin/env bash
# l04 verify: the monolith has been split into two stacks with their own state, nothing was
# recreated, and the legacy suffix is now managed.
#   1. work/network and work/app each plan clean (terraform plan -detailed-exitcode = 0);
#   2. network state holds exactly the network resources, app state exactly the app
#      resources plus random_id.legacy, at their original addresses;
#   3. every resource has the identity it had at setup (same IDs, hex, password), and the
#      app config file on disk is unchanged;
#   4. random_id.legacy has the hex in work/legacy-suffix.txt;
#   5. the monolith's state holds no resources, and its configuration (if any is left)
#      would not create anything.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform
require_cmd jq
WORK="$DRILL_DIR/work"
IDS="$WORK/.ids-at-setup.json"
[ -f "$IDS" ] && [ -f "$WORK/legacy-suffix.txt" ] || fail "work/ is missing or incomplete. Run ./setup.sh first."

_cache_base=${TF_PLUGIN_CACHE_DIR:-$HOME/.terraform.d/plugin-cache}
if [ -d "$_cache_base" ]; then
    export TF_PLUGIN_CACHE_DIR="$_cache_base/course-m08-l04"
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

NETWORK='random_id.network terraform_data.subnet["europe-west1"] terraform_data.subnet["us-central1"] terraform_data.vpc'
APP='local_file.app_config random_id.legacy random_password.db random_pet.app terraform_data.app'

ident() { # ident STATE_JSON: address -> identity, managed resources only
    jq -c '[.values.root_module.resources[]? | select(.mode == "managed") | {key: .address, value: (
              if .type == "random_id" then .values.hex
              elif .type == "random_password" then .values.result
              else .values.id end)}] | from_entries' "$1"
}

for stack in network app; do
    dir="$WORK/$stack"
    ls "$dir"/*.tf >/dev/null 2>&1 || fail "work/$stack has no configuration. Write the $stack stack there."
    [ -f "$dir/terraform.tfstate" ] || fail "work/$stack/terraform.tfstate does not exist. The $stack stack must have its own state, in its own backend."
    tf_init "$dir" "$tmp/$stack-init.log" || { tail -12 "$tmp/$stack-init.log" >&2; fail "terraform init failed in work/$stack (output above)."; }
    terraform -chdir="$dir" plan -input=false -no-color -lock=false -detailed-exitcode -out="$tmp/$stack.plan" >"$tmp/$stack-plan.log" 2>&1
    rc=$?
    case $rc in
        0) ;;
        2) grep -E '^  #|^Plan:|^Changes to Outputs' "$tmp/$stack-plan.log" | head -15 >&2
           fail "the plan in work/$stack is not clean (changes above). After the split, both stacks must plan 'No changes'." ;;
        *) sed -n '1,30p' "$tmp/$stack-plan.log" >&2; fail "terraform plan failed in work/$stack (output above)." ;;
    esac
    terraform -chdir="$dir" show -json >"$tmp/$stack-state.json" 2>/dev/null || fail "could not read work/$stack's state."
done

# 2. Each state holds exactly its own resources.
check_set() { # check_set STACK "WANT ADDRESSES"
    local got want
    got=$(jq -r '[.values.root_module.resources[]? | select(.mode == "managed") | .address] | sort | join(" ")' "$tmp/$1-state.json")
    want=$(tr ' ' '\n' <<<"$2" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')
    got=$(tr ' ' '\n' <<<"$got" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')
    [ "$got" = "$want" ] || fail "work/$1's state holds [$got]; it must hold exactly [$want]."
}
check_set network "$NETWORK"
check_set app "$APP"
jq -e '[.values.root_module.child_modules[]?] | length == 0' "$tmp/network-state.json" "$tmp/app-state.json" >/dev/null \
    || fail "keep every resource in the root module of its stack, at its original address."

# 3. Nothing was recreated.
got=$(jq -cS -s 'add' <(ident "$tmp/network-state.json") <(ident "$tmp/app-state.json"))
for addr in $(jq -r 'keys[]' "$IDS"); do
    want_v=$(jq -r --arg a "$addr" '.[$a]' "$IDS")
    got_v=$(jq -r --arg a "$addr" '.[$a] // "(missing)"' <<<"$got")
    [ "$got_v" = "$want_v" ] || fail "$addr was recreated or changed: it was '$want_v' at setup, now '$got_v'. The split must move state, not rebuild resources (./teardown.sh && ./setup.sh to start again)."
done
[ -f "$WORK/out/app.json" ] || fail "work/out/app.json (the app's config file) is gone."
cmp -s "$WORK/out/app.json" "$WORK/.app-json-at-setup" || fail "work/out/app.json changed since setup."

# 4. The legacy suffix is adopted, not regenerated.
want_hex=$(tr -d ' \n' <"$WORK/legacy-suffix.txt")
got_hex=$(jq -r '.["random_id.legacy"] // empty' <<<"$got")
[ "$got_hex" = "$want_hex" ] || fail "random_id.legacy has hex '$got_hex'; it must be the existing suffix '$want_hex' from legacy-suffix.txt."

# 5. The monolith no longer manages anything, and won't create anything either.
mono="$WORK/monolith"
if [ -f "$mono/terraform.tfstate" ]; then
    left=$(jq -r '[.resources[]? | select(.mode == "managed") | .type + "." + .name] | join(" ")' "$mono/terraform.tfstate")
    [ -z "$left" ] || fail "the monolith's state still holds: $left. Two states managing one object is how things get destroyed twice."
fi
if ls "$mono"/*.tf >/dev/null 2>&1; then
    tf_init "$mono" "$tmp/mono-init.log" || { tail -12 "$tmp/mono-init.log" >&2; fail "terraform init failed in work/monolith (output above). Fix or remove what's left of it."; }
    terraform -chdir="$mono" plan -input=false -no-color -lock=false -out="$tmp/mono.plan" >"$tmp/mono-plan.log" 2>&1 \
        || { sed -n '1,20p' "$tmp/mono-plan.log" >&2; fail "terraform plan failed in work/monolith (output above)."; }
    creates=$(terraform -chdir="$mono" show -json "$tmp/mono.plan" | jq -r '[.resource_changes[]? | select(.change.actions | index("create")) | .address] | join(" ")')
    [ -z "$creates" ] || fail "work/monolith's configuration would create: $creates. The next run of the old pipeline would duplicate them."
fi

pass "two stacks, two states, both plans clean, nothing recreated, and the legacy suffix is managed"
