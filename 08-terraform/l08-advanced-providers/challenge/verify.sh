#!/usr/bin/env bash
# l08 verify: plans a clean copy of work/ and reads the plan JSON to check which
# provider configuration every resource of every regional stack uses, then
# applies the copy (local state, local files only) and checks the outputs and
# the manifests.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform
require_cmd jq
WORK="$DRILL_DIR/work"
[ -f "$WORK/main.tf" ] || fail "work/ is missing. Run ./setup.sh first."

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
export TF_PLUGIN_CACHE_DIR="$tmp/plugin-cache"; mkdir -p "$TF_PLUGIN_CACHE_DIR"
d="$tmp/copy"; mkdir -p "$d"
(cd "$WORK" && tar cf - --exclude=.terraform --exclude='terraform.tfstate*' --exclude=out --exclude='*.tfplan' .) | (cd "$d" && tar xf -)

if ! terraform -chdir="$d" init -input=false -no-color >"$tmp/init.log" 2>&1; then
    grep -qiE 'registry|could not (retrieve|query)|failed to (install|query)|timeout' "$tmp/init.log" \
        && unrunnable "terraform init could not reach the registry: $(grep -m1 -i error "$tmp/init.log")"
    fail "terraform init failed: $(grep -m1 -A4 Error "$tmp/init.log")"
fi
terraform -chdir="$d" validate -no-color >"$tmp/validate.log" 2>&1 \
    || { sed -n '1,25p' "$tmp/validate.log" >&2; fail "terraform validate failed (output above)."; }
terraform -chdir="$d" plan -input=false -no-color -out="$tmp/p.tfplan" >"$tmp/plan.log" 2>&1 \
    || { sed -n '1,25p' "$tmp/plan.log" >&2; fail "terraform plan failed (output above)."; }
terraform -chdir="$d" show -json "$tmp/p.tfplan" >"$tmp/plan.json"

declare -A ALIAS=([us-east1]=us_east1 [europe-west1]=europe_west1 [asia-southeast1]=asia_southeast1)

# The provider configuration each resource of a module call resolves to, as
# "<resource address> <provider_config_key>". Module resources' keys are reported
# as the root configuration they were given.
keys_for() {
    jq -r --arg m "$1" '.configuration.root_module.module_calls[$m].module.resources[]?
        | "\(.address) \(.provider_config_key)"' "$tmp/plan.json"
}

# 1. Exactly the three stacks, as module calls named after their regions.
calls=$(jq -r '.configuration.root_module.module_calls // {} | keys | sort | join(" ")' "$tmp/plan.json")
for region in "${!ALIAS[@]}"; do
    m=${ALIAS[$region]}
    jq -e --arg m "$m" '.configuration.root_module.module_calls | has($m)' "$tmp/plan.json" >/dev/null \
        || fail "there is no module call named '$m' (for $region). Module calls found: ${calls:-none}."
done

# 2. Which provider configuration each stack's resources use.
seen=""
for region in "${!ALIAS[@]}"; do
    m=${ALIAS[$region]}
    keys=$(keys_for "$m")
    [ -n "$keys" ] || fail "module.$m has no resources in the plan configuration."
    regional=$(grep -E '^random_(pet\.cluster|id\.bucket) ' <<<"$keys" | awk '{print $2}' | sort -u)
    global=$(grep -E '^random_id\.dns_record ' <<<"$keys" | awk '{print $2}' | sort -u)
    [ -n "$regional" ] && [ -n "$global" ] || fail "module.$m is missing random_pet.cluster, random_id.bucket or random_id.dns_record."
    [ "$regional" = "random.$m" ] \
        || fail "module.$m's regional resources (cluster, bucket) use provider configuration '$(tr '\n' ' ' <<<"$regional")'; they must use random.$m, the $region configuration."
    [ "$global" = "random.global" ] \
        || fail "module.$m's DNS record uses provider configuration '$global'; it must use random.global, whatever the region."
    seen+="$m=$regional "
done
info "provider configurations: $seen+ dns records on random.global"

# 3. Nothing anywhere uses the unaliased random configuration.
default_users=$(jq -r '[.. | objects | select(has("provider_config_key")) | select(.provider_config_key == "random") | .address] | unique | join(", ")' "$tmp/plan.json")
[ -z "$default_users" ] || fail "these resources use the default (unaliased) random configuration: $default_users. Every random resource must use an aliased configuration."
for a in us_east1 europe_west1 asia_southeast1 global; do
    jq -e --arg a "$a" '.configuration.provider_config | has("random." + $a)' "$tmp/plan.json" >/dev/null \
        || fail "the root module has no provider \"random\" configuration with alias = \"$a\"."
done

# 4. Apply the copy and check what came out.
terraform -chdir="$d" apply -input=false -no-color "$tmp/p.tfplan" >"$tmp/apply.log" 2>&1 \
    || { tail -20 "$tmp/apply.log" >&2; fail "terraform apply failed in a clean copy (output above)."; }
stacks=$(terraform -chdir="$d" output -json stacks 2>/dev/null) || fail "there is no root output named 'stacks'."
got=$(jq -r 'keys | sort | join(" ")' <<<"$stacks")
[ "$got" = "asia-southeast1 europe-west1 us-east1" ] || fail "output 'stacks' must be keyed by the three regions; its keys are: $got"
for region in "${!ALIAS[@]}"; do
    for f in cluster_name bucket_name dns_name; do
        v=$(jq -r --arg r "$region" --arg f "$f" '.[$r][$f] // empty' <<<"$stacks")
        [[ "$v" == *"$region"* ]] || fail "stacks[\"$region\"].$f is '$v'; expected that stack's own value, which contains the region."
    done
    man="$d/out/$region.json"
    [ -f "$man" ] || fail "out/$region.json was not written."
    jq -e --arg r "$region" --argjson s "$(jq --arg r "$region" '.[$r]' <<<"$stacks")" \
        '.region == $r and .cluster == $s.cluster_name and .dns_name == $s.dns_name' "$man" >/dev/null \
        || fail "out/$region.json does not match stacks[\"$region\"]."
done
n=$(jq -r '[.[] | .cluster_name] | unique | length' <<<"$stacks")
[ "$n" -eq 3 ] || fail "the three stacks do not have three distinct clusters."

pass "three regional stacks, each on its own aliased provider configuration, DNS on the global one"
