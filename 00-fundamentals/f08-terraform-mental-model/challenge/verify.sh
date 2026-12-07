#!/usr/bin/env bash
# f08 verify: the refactored configuration plans with no destroy and no create,
# the instance suffixes are the ones setup.sh created, resources are keyed by
# service name, and no output exposes the database password in plain text.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform
require_cmd jq
WORK="$DRILL_DIR/work"
[ -f "$WORK/.suffixes-at-setup.json" ] || fail "work/ is missing or incomplete. Run ./setup.sh first."
[ -f "$WORK/terraform.tfstate" ] || fail "work/terraform.tfstate is missing. Run ./teardown.sh && ./setup.sh."

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

terraform -chdir="$WORK" init -input=false -no-color >"$tmp/init.log" 2>&1 \
    || unrunnable "terraform init failed: $(tail -3 "$tmp/init.log")"

terraform -chdir="$WORK" plan -input=false -no-color -lock=false -detailed-exitcode -out="$tmp/plan.bin" >"$tmp/plan.log" 2>&1
rc=$?
[ $rc -eq 1 ] && { sed -n '1,30p' "$tmp/plan.log" >&2; fail "terraform plan failed (output above)."; }

terraform -chdir="$WORK" show -json "$tmp/plan.bin" >"$tmp/plan.json" 2>/dev/null \
    || fail "could not read the plan with terraform show -json."
terraform -chdir="$WORK" show -json >"$tmp/state.json" 2>/dev/null \
    || fail "could not read the current state with terraform show -json."

# 1. Nothing is destroyed or created (a replace counts as both).
bad=$(jq -r '[.resource_changes[]? | select(.change.actions | (index("delete") or index("create")))
              | "\(.address) \(.change.actions | join("/"))"] | .[]' "$tmp/plan.json")
if [ -n "$bad" ]; then
    info "planned destroy/create:"; while read -r l; do info "  $l"; done <<<"$bad"
    fail "the plan still destroys or creates resources."
fi

# 2. The refactor itself stays: resources are keyed by service name.
for type in random_id.suffix local_file.config; do
    for svc in api web worker; do
        addr="$type[\"$svc\"]"
        jq -e --arg a "$addr" '[.planned_values.root_module.resources[]? | select(.address == $a)] | length == 1' \
            "$tmp/plan.json" >/dev/null || fail "$addr is not in the plan. Keep the for_each refactor, keyed by service name."
    done
done

# 3. The suffixes are the ones that existed before the refactor.
got=$(jq -cS '[.planned_values.root_module.resources[] | select(.type == "random_id")
               | {key: (.index | tostring), value: .values.hex}] | from_entries' "$tmp/plan.json")
want=$(jq -cS . "$WORK/.suffixes-at-setup.json")
[ "$got" = "$want" ] || fail "instance suffixes changed: was $want, plan has $got."

# 4. No output prints the database password in plain text.
pw=$(jq -r '[.values.root_module.resources[]? | select(.type == "random_password") | .values.result] | first // empty' "$tmp/state.json")
[ -n "$pw" ] || fail "no random_password found in state; the database password must still be managed here."
leak=$(jq -r --arg pw "$pw" '.planned_values.outputs // {} | to_entries[]
           | select(.value.sensitive != true) | select(.value.value | tojson | contains($pw)) | .key' "$tmp/plan.json")
[ -z "$leak" ] || fail "output '$leak' exposes the database password in plain text."

pass "zero destroys, suffixes unchanged, keyed by name, and no plaintext secret output"
