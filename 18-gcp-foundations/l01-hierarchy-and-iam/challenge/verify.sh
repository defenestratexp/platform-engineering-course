#!/usr/bin/env bash
# l01 verify: loads work/policies.json into tools/iamsim.py (the IAM model), rejects it if
# the IAM API would, checks the platform's IAM rules (no basic roles, no public or
# individual grants, impersonation only on service accounts), runs every access check in
# spec/requirements.json, then adds two later grants to a copy and checks that the key
# guardrail still holds.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3

F="$DRILL_DIR/work/policies.json"
[ -f "$F" ] || fail "work/policies.json is missing. Run ./setup.sh first."

python3 - "$DRILL_DIR" "$F" <<'PY'
import copy, json, sys
DIR, F = sys.argv[1], sys.argv[2]
sys.path.insert(0, f"{DIR}/tools")
import iamsim

try:
    pol = json.load(open(F))
    org = iamsim.Org(pol)
except json.JSONDecodeError as e:
    print(f"work/policies.json is not valid JSON: {e}", file=sys.stderr); sys.exit(1)
except iamsim.PolicyError as e:
    print(f"the IAM API would reject work/policies.json: {e}", file=sys.stderr); sys.exit(1)

problems = []
# Platform IAM rules (README, "House rules").
IMPERSONATION = {"roles/iam.serviceAccountUser", "roles/iam.serviceAccountTokenCreator",
                 "roles/iam.workloadIdentityUser"}
for node, binds in org.allow.items():
    for b in binds:
        for m in b["members"]:
            if b["role"] in org.basic:
                problems.append(f"H1: {b['role']} (a basic role) is granted to {m} on {node}")
            if m in ("allUsers", "allAuthenticatedUsers"):
                problems.append(f"H2: {b['role']} is granted to {m} on {node}")
            if m.startswith("user:"):
                problems.append(f"H3: {b['role']} is granted to an individual, {m}, on {node}")
            if m.startswith("domain:") or (":" in m and m.split("@")[-1] not in ("example.com", "platform-ci.iam.gserviceaccount.com", "shop-prod.iam.gserviceaccount.com", "shop-dev.iam.gserviceaccount.com")):
                problems.append(f"H4: {m} on {node} is outside the identities this org grants to")
        if b["role"] in IMPERSONATION and node in org.nodes:
            problems.append(f"H5: {b['role']} is granted on {node}; impersonation roles go on the service account itself")

def run(o, checks, label=""):
    for c in checks:
        at = c.get("at", iamsim.NOW)
        got, *_ = o.evaluate(c["principal"], c["permission"], c["resource"], at)
        if got != c["expect"]:
            when = f" at {at}" if "at" in c else ""
            problems.append(f"{c['req']}{label}: {c['principal']} {c['permission']} on {c['resource']}{when} is {got}; the spec says {c['expect']}")

spec = json.load(open(f"{DIR}/spec/requirements.json"))
run(org, spec["checks"])

g = spec["guardrail_checks"]
pol2 = copy.deepcopy(pol)
for add in g["add_bindings"]:
    node = pol2.setdefault("allow", {}).setdefault(add["node"], {"version": 1, "bindings": []})
    node.setdefault("bindings", []).append({"role": add["role"], "members": [add["member"]]})
try:
    run(iamsim.Org(pol2), g["checks"], " (after the later key-admin grants)")
except iamsim.PolicyError as e:
    problems.append(f"R7: adding the later grants made the policy invalid: {e}")

if problems:
    print(f"{len(problems)} problem(s):", file=sys.stderr)
    for p in problems[:40]:
        print(f"    - {p}", file=sys.stderr)
    if len(problems) > 40:
        print(f"    ... and {len(problems) - 40} more", file=sys.stderr)
    sys.exit(1)
n = len(spec["checks"]) + len(g["checks"])
print(f"  {n} access checks match the spec; house rules hold.")
PY
[ $? = 0 ] || fail "the policies don't meet the spec (list above). Use tools/iamsim.py check to see why."
pass "every access check and house rule holds: least privilege, as signed off."
