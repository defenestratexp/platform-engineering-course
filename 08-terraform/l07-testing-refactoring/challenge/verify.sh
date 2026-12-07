#!/usr/bin/env bash
# l07 verify, two parts.
#
# Part 1, mutation grading. Your tests (work/modules/subnets/tests/ and any
# *.tftest.hcl next to the module) must PASS against the original module and
# against your refactored module, and must FAIL against each of several mutants:
# copies of the original module with one small, realistic bug planted.
#
# Part 2, the refactor. Your refactored module and consumer must plan with no
# changes at all against the consumer's state as setup.sh created it, with the
# resources at their new addresses.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform
require_cmd jq
require_cmd python3
WORK="$DRILL_DIR/work"
ORIG="$DRILL_DIR/starter/modules/subnets"
[ -f "$WORK/.state-at-setup.tfstate" ] || fail "work/ is missing or incomplete. Run ./setup.sh first."

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
export TF_PLUGIN_CACHE_DIR="$tmp/plugin-cache"; mkdir -p "$TF_PLUGIN_CACHE_DIR"

# copy_tests <dest-module-dir>: your tests, and nothing else of yours.
copy_tests() {
    local dst=$1
    [ -d "$WORK/modules/subnets/tests" ] && cp -R "$WORK/modules/subnets/tests" "$dst/tests"
    find "$WORK/modules/subnets" -maxdepth 1 -name '*.tftest.hcl' -exec cp {} "$dst/" \;
    return 0
}
count_runs() { cat "$1"/*.tftest.hcl "$1"/tests/*.tftest.hcl 2>/dev/null | grep -cE '^[[:space:]]*run[[:space:]]+"'; }

# run_tests <module-dir> <label>: sets $rc to terraform test's exit code.
run_tests() {
    local dir=$1 label=$2
    if ! terraform -chdir="$dir" init -input=false -no-color >"$tmp/$label.init" 2>&1; then
        if grep -qiE 'registry|could not (retrieve|query)|failed to install|timeout' "$tmp/$label.init"; then
            unrunnable "terraform init could not reach the registry: $(grep -m1 -i error "$tmp/$label.init")"
        fi
        rc=99; return
    fi
    timeout 300 terraform -chdir="$dir" test -no-color >"$tmp/$label.test" 2>&1
    rc=$?
}

# ------------------------------------------------------------- part 1 -------
mkdir -p "$tmp/orig"; cp "$ORIG"/*.tf "$tmp/orig/"; copy_tests "$tmp/orig"
runs=$(count_runs "$tmp/orig")
[ "${runs:-0}" -ge 1 ] || fail "no run blocks found. Write .tftest.hcl files in work/modules/subnets/tests/."

run_tests "$tmp/orig" orig
if [ "$rc" -ne 0 ]; then
    sed -n '1,40p' "$tmp/orig.test" "$tmp/orig.init" 2>/dev/null | while IFS= read -r l; do info "$l"; done
    fail "your tests do not pass against the original module (exit $rc). A test that fails on correct code is a broken test."
fi
info "original module: your $runs run block(s) pass"

# Your refactored module must pass the same tests: they test the interface.
rm -rf "$tmp/mine"; mkdir -p "$tmp/mine"
(cd "$WORK/modules/subnets" && tar cf - --exclude=.terraform --exclude='terraform.tfstate*' .) | (cd "$tmp/mine" && tar xf -)
run_tests "$tmp/mine" mine
if [ "$rc" -ne 0 ]; then
    sed -n '1,40p' "$tmp/mine.test" "$tmp/mine.init" 2>/dev/null | while IFS= read -r l; do info "$l"; done
    fail "your tests do not pass against your own module in work/modules/subnets (exit $rc). An internal refactor must not break tests that check the interface."
fi
info "your module: tests pass"

# mutant <id> <file> <from> <to> <what it breaks>
survived=()
mutant() {
    local id=$1 file=$2 from=$3 to=$4 what=$5 d="$tmp/mut-$1"
    rm -rf "$d"; mkdir -p "$d"; cp "$ORIG"/*.tf "$d/"; copy_tests "$d"
    python3 - "$d/$file" "$from" "$to" <<'PY' || unrunnable "mutant $id could not be applied; starter/ has been changed."
import sys
p, a, b = sys.argv[1:4]
s = open(p).read()
if a not in s:
    sys.exit(1)
open(p, "w").write(s.replace(a, b))
PY
    run_tests "$d" "mut-$id"
    if [ "$rc" -eq 0 ]; then
        survived+=("$id: $what")
        info "mutant $id survived: $what"
    else
        info "mutant $id killed"
    fi
}

mutant M1 main.tf 'cidrsubnet(var.cidr, 2, i)' 'cidrsubnet(var.cidr, 3, i)' \
    "each region's block is the wrong size"
mutant M2 variables.tf '(1[2-9]|20)' '(1[2-9]|2[0-9])' \
    "cidr validation lets ranges smaller than /20 through"
mutant M3 main.tf '"${r}-private" = { region' '"private-${r}" = { region' \
    "subnets are keyed with a different key"
mutant M4 main.tf 'cidrsubnet(block, 2, 2)' 'cidrsubnet(block, 2, 1)' \
    "the public subnet overlaps the private one"
mutant M5 main.tf '"${var.name}-${each.value.region}-${each.value.tier}"' '"${var.name}-${each.value.tier}"' \
    "subnet names lose the region, so they collide across regions"
mutant M6 variables.tf '&& length(distinct(var.regions)) == length(var.regions)' '' \
    "duplicate regions are no longer rejected by validation"

if [ ${#survived[@]} -gt 0 ]; then
    for s in "${survived[@]}"; do info "survived: $s"; done
    fail "${#survived[@]} of 6 mutants survived: your tests passed against a module with that bug. Add tests that would catch it."
fi
info "all 6 mutants killed"

# ------------------------------------------------------------- part 2 -------
p2="$tmp/p2"; mkdir -p "$p2"
(cd "$WORK" && tar cf - --exclude=.terraform --exclude='terraform.tfstate*' --exclude='.terraform.lock.hcl' modules consumer) | (cd "$p2" && tar xf -)
cp "$WORK/.state-at-setup.tfstate" "$p2/consumer/terraform.tfstate"
terraform -chdir="$p2/consumer" init -input=false -no-color >"$tmp/p2.init" 2>&1 \
    || fail "terraform init failed in consumer/: $(grep -m1 -A3 Error "$tmp/p2.init")"
terraform -chdir="$p2/consumer" plan -input=false -no-color -lock=false -out="$tmp/p2.tfplan" >"$tmp/p2.plan" 2>&1 \
    || { sed -n '1,30p' "$tmp/p2.plan" >&2; fail "terraform plan failed in consumer/ (output above)."; }
terraform -chdir="$p2/consumer" show -json "$tmp/p2.tfplan" >"$tmp/p2.json"

bad=$(jq -r '[.resource_changes[]? | select(.change.actions != ["no-op"]) | "\(.address) \(.change.actions | join("/"))"] | .[]' "$tmp/p2.json")
if [ -n "$bad" ]; then
    while IFS= read -r l; do info "  $l"; done <<<"$bad"
    fail "the consumer's plan is not clean against its existing state. Nothing may be created, changed or destroyed."
fi

for region in us-east1 europe-west1 asia-southeast1; do
    for tier in private public; do
        a="module.network.module.layout.terraform_data.this[\"$region-$tier\"]"
        jq -e --arg a "$a" '[.resource_changes[] | select(.address == $a)] | length == 1' "$tmp/p2.json" >/dev/null \
            || fail "$a is not in the plan. The subnet resource must be terraform_data.this inside a child module called layout, and the consumer's call must be named network."
    done
done
jq -e '[.resource_changes[] | select(.address == "module.network.random_id.suffix")] | length == 1' "$tmp/p2.json" >/dev/null \
    || fail "module.network.random_id.suffix is not in the plan. The network suffix stays in the subnets module itself."

want=$(jq -cS '.outputs | map_values(.value)' "$WORK/.state-at-setup.tfstate")
got=$(jq -cS '.planned_values.outputs | map_values(.value)' "$tmp/p2.json")
[ "$want" = "$got" ] || fail "the consumer's outputs changed: was $want, now $got."
info "refactor: plan is clean, resources at their new addresses, outputs unchanged"

pass "tests pass on correct code, kill all 6 mutants, and the refactor plans clean"
