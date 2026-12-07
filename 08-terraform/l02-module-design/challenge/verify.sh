#!/usr/bin/env bash
# l02 verify: the three stacks now come from one local module called with for_each, and
# the refactor changes nothing real.
#   1. plan in work/ has no create, update or delete (moves are fine) and the
#      service_names output is unchanged;
#   2. every stack's suffix and service record are the ones setup.sh created;
#   3. the stacks live at module.<call>["payments"|"search"|"ledger"], the call's source is
#      a directory under ./modules/, and nothing but the shared random_pet is left at root;
#   4. the module's interface holds: required inputs are required, typed and described,
#      bad values are rejected, and the outputs exist and are described.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform
require_cmd jq
WORK="$DRILL_DIR/work"
[ -f "$WORK/.ids-at-setup.json" ] || fail "work/ is missing or incomplete. Run ./setup.sh first."
[ -f "$WORK/terraform.tfstate" ] || fail "work/terraform.tfstate is missing. Run ./teardown.sh && ./setup.sh."

_cache_base=${TF_PLUGIN_CACHE_DIR:-$HOME/.terraform.d/plugin-cache}
if [ -d "$_cache_base" ]; then
    export TF_PLUGIN_CACHE_DIR="$_cache_base/course-m08-l02"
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
STACKS="payments search ledger"

# ------------------------------------------------------------ 1. the plan ----
tf_init "$WORK" "$tmp/init.log" || { tail -15 "$tmp/init.log" >&2; fail "terraform init failed in work/ (output above)."; }
terraform -chdir="$WORK" plan -input=false -no-color -lock=false -out="$tmp/plan.bin" >"$tmp/plan.log" 2>&1 \
    || { sed -n '1,40p' "$tmp/plan.log" >&2; fail "terraform plan failed in work/ (output above)."; }
terraform -chdir="$WORK" show -json "$tmp/plan.bin" >"$tmp/plan.json" 2>/dev/null \
    || fail "could not read the plan with terraform show -json."

changes=$(jq -r '[.resource_changes[]? | select(.change.actions != ["no-op"] and .change.actions != ["read"])
                  | "\(.change.actions | join("/")) \(.address)"] | .[]' "$tmp/plan.json")
if [ -n "$changes" ]; then
    info "planned changes:"; while read -r l; do info "  $l"; done <<<"$changes"
    fail "the plan changes real resources. A refactor must plan 0 to add, 0 to change, 0 to destroy."
fi
moves=$(jq '[.resource_changes[]? | select(.previous_address != null)] | length' "$tmp/plan.json")

want_names=$(jq -cS '.names' "$WORK/.ids-at-setup.json")
got_names=$(jq -cS '.planned_values.outputs.service_names.value // null' "$tmp/plan.json")
[ "$got_names" = "$want_names" ] || fail "output service_names changed: was $want_names, now $got_names. Keep the root output, with the same value."

# ---------------------------------------------- 2/3. where things live now ----
resources=$(jq -c '[.planned_values.root_module as $r
                    | ($r.resources // []) + ([$r.child_modules[]? | .resources[]?])
                    | .[] | {address, type, values}]' "$tmp/plan.json")
root_left=$(jq -r '[.planned_values.root_module.resources[]? | .address | select(. != "random_pet.platform")] | join(" ")' "$tmp/plan.json")
[ -z "$root_left" ] || fail "these resources are still in the root module: $root_left. Every stack's resources belong in the module."
jq -e '[.planned_values.root_module.resources[]? | select(.address == "random_pet.platform")] | length == 1' "$tmp/plan.json" >/dev/null \
    || fail "random_pet.platform must stay in the root module (it is shared by every stack)."

call=$(jq -r '[.[] | .address | capture("^module\\.(?<c>[^.\\[]+)\\[\"payments\"\\]\\.") | .c] | first // empty' <<<"$resources")
[ -n "$call" ] || fail "no resources at module.<name>[\"payments\"]. Call the module once, with for_each keyed by team name."
for s in $STACKS; do
    n=$(jq --arg p "module.$call[\"$s\"]." '[.[] | select(.address | startswith($p))] | length' <<<"$resources")
    [ "$n" -eq 3 ] || fail "module.$call[\"$s\"] has $n resources; each stack has 3 (suffix, service record, config file)."
done
extra=$(jq -r --arg c "module.$call[" '[.[] | .address | select(startswith("module.")) | select(startswith($c) | not)] | join(" ")' <<<"$resources")
[ -z "$extra" ] || fail "resources outside module.$call: $extra. One module call, with for_each, should hold all three stacks."
keys=$(jq -r --arg c "module.$call[" '[.[] | .address | select(startswith($c)) | capture("\\[\"(?<k>[^\"]+)\"\\]") | .k] | unique | join(" ")' <<<"$resources")
[ "$keys" = "ledger payments search" ] || fail "module.$call has instance keys '$keys'; want exactly ledger, payments, search."

for s in $STACKS; do
    want_hex=$(jq -r --arg s "$s" '.suffix[$s]' "$WORK/.ids-at-setup.json")
    got_hex=$(jq -r --arg p "module.$call[\"$s\"]." '[.[] | select(.address | startswith($p)) | select(.type == "random_id") | .values.hex] | first // empty' <<<"$resources")
    [ "$got_hex" = "$want_hex" ] || fail "$s's suffix is '$got_hex', but it was '$want_hex' before the refactor."
    want_id=$(jq -r --arg s "$s" '.service[$s]' "$WORK/.ids-at-setup.json")
    got_id=$(jq -r --arg p "module.$call[\"$s\"]." '[.[] | select(.address | startswith($p)) | select(.type == "terraform_data") | .values.id] | first // empty' <<<"$resources")
    [ "$got_id" = "$want_id" ] || fail "$s's service record has id '$got_id', but it was '$want_id' before the refactor (it was recreated)."
done

src=$(jq -r --arg c "$call" '.configuration.root_module.module_calls[$c].source // empty' "$tmp/plan.json")
[[ $src == ./modules/* ]] || fail "module \"$call\" has source '$src'; the module must live in a directory under ./modules/."
moddir="$WORK/${src#./}"
[ -d "$moddir" ] || fail "module source $src does not exist under work/."

# ------------------------------------------------------- 4. the interface ----
modcfg=$(jq -c --arg c "$call" '.configuration.root_module.module_calls[$c].module' "$tmp/plan.json")
REQUIRED="name platform region tier replicas"
for v in $REQUIRED suffix_bytes extra_labels; do
    jq -e --arg v "$v" '.variables[$v] != null' <<<"$modcfg" >/dev/null || fail "the module has no input variable '$v' (see the interface in README.md)."
    jq -e --arg v "$v" '(.variables[$v].description // "") | length > 0' <<<"$modcfg" >/dev/null \
        || fail "module variable '$v' has no description. The interface is the module's documentation."
done
for v in $REQUIRED; do
    jq -e --arg v "$v" '.variables[$v] | has("default") | not' <<<"$modcfg" >/dev/null \
        || fail "module variable '$v' has a default; it must be required."
done
jq -e '.variables.suffix_bytes.default == 4' <<<"$modcfg" >/dev/null || fail "module variable 'suffix_bytes' must default to 4."
jq -e '.variables.extra_labels.default == {}' <<<"$modcfg" >/dev/null || fail "module variable 'extra_labels' must default to an empty map."
for o in suffix service_name config_path; do
    jq -e --arg o "$o" '.outputs[$o] != null' <<<"$modcfg" >/dev/null || fail "the module has no output '$o'."
    jq -e --arg o "$o" '(.outputs[$o].description // "") | length > 0' <<<"$modcfg" >/dev/null \
        || fail "module output '$o' has no description."
done
others=$(jq -r --arg req "$REQUIRED suffix_bytes extra_labels" '($req | split(" ")) as $known
          | [.variables | to_entries[] | select(.key as $k | $known | index($k) | not) | select(.value | has("default") | not) | .key] | join(" ")' <<<"$modcfg")
[ -z "$others" ] || fail "module variables without a default that aren't in the interface: $others. Extra inputs must be optional."

# Call a copy of the module from a scratch root with good and bad inputs.
probe="$tmp/probe"; mkdir -p "$probe"
cp -R "$moddir" "$probe/mod"
cp "$WORK/.terraform.lock.hcl" "$probe/" 2>/dev/null || true
write_probe() { # write_probe "<extra or overriding argument lines>" [omit-var]
    local omit=${2:-}
    {
        echo 'module "probe" {'
        echo '  source = "./mod"'
        for kv in 'name = "probe-svc"' 'platform = "probe-platform"' 'region = "us-east1"' 'tier = "standard"' 'replicas = 2'; do
            k=${kv%% *}
            [ "$k" = "$omit" ] && continue
            grep -qE "^[[:space:]]*$k[[:space:]]*=" <<<"$1" && continue
            echo "  $kv"
        done
        [ -n "$1" ] && echo "$1"
        echo '}'
    } >"$probe/main.tf"
}
probe_plan() { terraform -chdir="$probe" plan -input=false -no-color -refresh=false -lock=false >"$tmp/probe.log" 2>&1; }

write_probe ""
tf_init "$probe" "$tmp/pinit.log" || { tail -15 "$tmp/pinit.log" >&2; fail "terraform init failed for a scratch root calling your module (output above)."; }
probe_plan || { sed -n '1,30p' "$tmp/probe.log" >&2; fail "calling the module with only the required inputs failed (output above)."; }

for v in $REQUIRED; do
    write_probe "" "$v"
    probe_plan && fail "calling the module without '$v' succeeded; '$v' must be required."
    grep -q "Missing required argument" "$tmp/probe.log" && grep -q "\"$v\"" "$tmp/probe.log" \
        || { sed -n '1,15p' "$tmp/probe.log" >&2; fail "leaving out '$v' did not fail with 'Missing required argument' (output above)."; }
done

expect_reject() { # expect_reject "<arg line>" "<header regex>" "<why>"
    write_probe "  $1"
    if probe_plan; then fail "the module accepted $1; $3"; fi
    grep -qE "$2" "$tmp/probe.log" || { sed -n '1,20p' "$tmp/probe.log" >&2; fail "the module rejected $1, but not through its input type or validation (output above). $3"; }
}
TYPE='Invalid value for input variable'
VALID='Invalid value for variable'
expect_reject 'replicas = "three"' "$TYPE" "replicas must be typed as a number."
expect_reject 'region = ["us-east1"]' "$TYPE" "region must be typed as a string."
expect_reject 'extra_labels = ["a"]' "$TYPE" "extra_labels must be typed as a map of strings."
expect_reject 'suffix_bytes = "long"' "$TYPE" "suffix_bytes must be typed as a number."
expect_reject 'replicas = 0' "$VALID" "replicas must be validated: a whole number from 1 to 10."
expect_reject 'replicas = 11' "$VALID" "replicas must be validated: a whole number from 1 to 10."
expect_reject 'replicas = 2.5' "$VALID" "replicas must be validated: a whole number from 1 to 10."
expect_reject 'tier = "gold"' "$VALID" "tier must be validated: critical, standard or batch."
expect_reject 'name = "Payments_API"' "$VALID" "name must be validated: lowercase letters, digits and hyphens, starting with a letter."

write_probe '  tier = "batch"
  replicas = 10
  name = "a1-b2"'
probe_plan || { sed -n '1,20p' "$tmp/probe.log" >&2; fail "the module rejected valid input (tier batch, replicas 10, name a1-b2; output above)."; }

pass "three stacks from one module with for_each, $moves resources moved, nothing created or destroyed, interface typed, validated and documented"
