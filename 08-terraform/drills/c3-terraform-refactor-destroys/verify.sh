#!/usr/bin/env bash
# Objective pass/fail for c3-terraform-refactor-destroys. No self-grading.
#
# Asserts the SYMPTOM is gone: the refactor has landed (state tracks the storage
# resources inside a module), the plan is clean, and the live objects are the
# originals - not recreated. Any fix that gets there passes. Applying the PR's
# original plan recreates them, and reverting the refactor drops the module;
# both fail.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform "Install it into ~/.local/bin from releases.hashicorp.com."
require_cmd python3
[ -f "$DRILL_DIR/.drill-baseline.json" ] || unrunnable "no baseline - run ./setup.sh first."
tf() { terraform -chdir="$DRILL_DIR" "$@"; }
trap 'rm -f "$DRILL_DIR"/.verify.*' EXIT

tf plan -input=false -lock=false -detailed-exitcode -out=.verify.tfplan >"$DRILL_DIR/.verify.log" 2>&1
case $? in
    0) ;;
    2)
        # Distinguish "nothing destructive left, just not applied yet" (pending
        # moves, or the new outputs) from real resource changes.
        if tf show -json .verify.tfplan | python3 -c '
import json, sys
rc = json.load(sys.stdin).get("resource_changes", [])
sys.exit(0 if all(r["change"]["actions"] == ["no-op"] for r in rc) else 1)'; then
            fail "nothing is destroyed any more - the plan only has moves or output updates left. Apply it so state matches the refactor."
        fi
        fail "the plan still proposes changes - see: terraform plan" ;;
    *) fail "terraform plan errors - see: terraform plan" ;;
esac

tf show -json > "$DRILL_DIR/.verify.json" || fail "could not read state"
python3 - "$DRILL_DIR/.drill-baseline.json" "$DRILL_DIR/.verify.json" <<'PY' || exit 1
import json, sys, hashlib
base = json.load(open(sys.argv[1]))
values = json.load(open(sys.argv[2])).get("values", {}).get("root_module", {})

def bad(msg):
    print(f"FAIL: {msg}", file=sys.stderr); sys.exit(1)

root = {r["type"]: r for r in values.get("resources", [])}
in_modules = {}
for m in values.get("child_modules", []):
    for r in m.get("resources", []):
        in_modules[r["type"]] = r

for t in ("random_id", "random_password"):
    if t in root:
        bad(f"{root[t]['address']} is still a root-level resource. PR #412's refactor has to land, not be reverted.")
    if t not in in_modules:
        bad(f"no {t} is tracked inside a module in state.")

if in_modules["random_id"]["values"]["hex"] != base["bucket_suffix"]:
    bad("the bucket suffix changed, so this is a new, empty bucket. The original was destroyed.")
pw = in_modules["random_password"]["values"]["result"]
if hashlib.sha256(pw.encode()).hexdigest() != base["db_admin_sha256"]:
    bad("the database admin password changed. Every service is now locked out.")
if root.get("random_pet", {}).get("values", {}).get("id") != base["cluster_name"]:
    bad("the cluster name changed, and the PR never touched it.")
PY
pass "the refactor has landed, the plan is clean, and the bucket and password are the originals."
