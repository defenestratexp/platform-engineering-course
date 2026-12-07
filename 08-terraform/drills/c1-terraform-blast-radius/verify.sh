#!/usr/bin/env bash
# Objective pass/fail for c1-terraform-blast-radius. No self-grading.
#
# Asserts the SYMPTOM is gone: a plan for the current config retires billing and
# touches nothing else, and the surviving services still hold the signing keys
# they had before the PR. Any viable fix passes - for_each with moved blocks,
# for_each with state mv, or anything else that keeps those keys. Applying the
# original plan "to get it over with" regenerates keys, and fails.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform "Install it into ~/.local/bin from releases.hashicorp.com."
require_cmd python3
[ -f "$DRILL_DIR/.drill-baseline.json" ] || unrunnable "no baseline - run ./setup.sh first."
tf() { terraform -chdir="$DRILL_DIR" "$@"; }
trap 'rm -f "$DRILL_DIR"/.verify.*' EXIT

tf plan -input=false -lock=false -out=.verify.tfplan >"$DRILL_DIR/.verify.log" 2>&1 \
    || fail "terraform plan errors - see: terraform plan"
tf show -json .verify.tfplan > "$DRILL_DIR/.verify.json" || fail "could not read the plan"

python3 - "$DRILL_DIR/.drill-baseline.json" "$DRILL_DIR/.verify.json" "$DRILL_DIR/rendered" <<'PY' || exit 1
import json, sys, os
baseline = json.load(open(sys.argv[1]))
plan = json.load(open(sys.argv[2]))
RETIRED = "billing"
survivors = {s: k for s, k in baseline.items() if s != RETIRED}

def bad(msg):
    print(f"FAIL: {msg}", file=sys.stderr); sys.exit(1)

def service_of(values):
    if not values:
        return None
    keepers = values.get("keepers") or {}
    if "service" in keepers:
        return keepers["service"]
    fn = values.get("filename")
    return os.path.basename(fn).rsplit(".conf", 1)[0] if fn else None

# 1. Nothing is created or replaced, and only billing is destroyed.
for rc in plan.get("resource_changes", []):
    acts = rc["change"]["actions"]
    if acts in (["no-op"], ["read"], ["update"]):
        continue
    before = service_of(rc["change"].get("before"))
    after = service_of(rc["change"].get("after"))
    if "create" in acts:
        who = after or before
        bad(f"the plan creates or replaces {rc['address']} (it would become {who}). "
            f"A surviving service would get a new signing key.")
    if "delete" in acts and before != RETIRED:
        bad(f"the plan destroys {rc['address']} ({before}), which is not being retired.")

# 2. The surviving services still hold their original keys.
def walk(mod):
    yield from mod.get("resources", [])
    for c in mod.get("child_modules", []):
        yield from walk(c)

live = {}
for r in walk((plan.get("prior_state") or {}).get("values", {}).get("root_module", {})):
    if r["type"] == "random_id":
        live[r["values"]["keepers"]["service"]] = r["values"]["hex"]
for svc, key in survivors.items():
    if svc not in live:
        bad(f"{svc} has no signing key in state any more.")
    if live[svc] != key:
        bad(f"{svc}'s signing key changed ({key[:8]}... -> {live[svc][:8]}...). Every {svc} client is now broken.")

# 3. billing is actually being retired, not quietly kept.
for r in walk(plan.get("planned_values", {}).get("root_module", {})):
    if service_of(r.get("values")) == RETIRED:
        bad("billing is still in the planned configuration. The PR's intent was to retire it.")

# 4. The config files on disk still carry the original keys.
for svc, key in survivors.items():
    path = os.path.join(sys.argv[3], f"{svc}.conf")
    if not os.path.exists(path) or key not in open(path).read():
        bad(f"rendered/{svc}.conf no longer carries {svc}'s original signing key.")
PY

pass "billing is retired and auth, catalog and search keep their signing keys."
