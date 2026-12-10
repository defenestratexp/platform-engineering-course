#!/usr/bin/env bash
# l02 verify: loads work/policies.json and work/custom-constraints.json into
# tools/orgpolicy.py (the Organization Policy model), rejects them if the API would, then
# decides every case in spec/cases.json and the held-out cases in spec/heldout.dat. Each
# decision, the constraints it violates and its dry-run violations must match the rules.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3

[ -f "$DRILL_DIR/work/policies.json" ] || fail "work/policies.json is missing. Run ./setup.sh first."

python3 - "$DRILL_DIR" <<'PY'
import base64, json, sys, zlib
DIR = sys.argv[1]
sys.path.insert(0, f"{DIR}/tools")
import orgpolicy
try:
    m = orgpolicy.load_model(f"{DIR}/work/policies.json", f"{DIR}/work/custom-constraints.json")
except orgpolicy.PolicyError as e:
    print(f"the Organization Policy API would reject this: {e}", file=sys.stderr); sys.exit(1)
except json.JSONDecodeError as e:
    print(f"a work/ file is not valid JSON: {e}", file=sys.stderr); sys.exit(1)

visible = json.load(open(f"{DIR}/spec/cases.json"))["cases"]
held = json.loads(zlib.decompress(base64.b64decode(open(f"{DIR}/spec/heldout.dat").read())))
problems = []
for label, cases in (("", visible), ("held-out ", held)):
    for c in cases:
        try:
            d, v, dr = m.decide(c)
        except orgpolicy.PolicyError as e:
            problems.append(f"{c['id']}: {e}"); continue
        w = c["expect"]
        r = c["resource"]
        what = f"{c['operation']} in {c['project']} {json.dumps(r, separators=(',', ':'))}"
        if d != w["decision"]:
            why = f" (violates {', '.join(v)})" if v else ""
            problems.append(f"{label}{c['id']}: {what} is {d}{why}; the rules say {w['decision']}")
        elif v != w["violations"]:
            problems.append(f"{label}{c['id']}: {what} is {d} as it should be, but for {', '.join(v) or 'no constraint'} instead of the constraint(s) the rules give")
        if dr != w["dry_run"]:
            problems.append(f"{label}{c['id']}: {what}: dry-run violations are [{', '.join(dr)}]; the rules expect [{', '.join(w['dry_run'])}]")
if problems:
    print(f"{len(problems)} problem(s):", file=sys.stderr)
    for p in problems:
        print(f"    - {p}", file=sys.stderr)
    sys.exit(1)
print(f"  {len(visible)} visible and {len(held)} held-out cases decided as the rules require.")
PY
[ $? = 0 ] || fail "the policy set doesn't implement the guardrails (list above). Use tools/orgpolicy.py effective to see why."
pass "every guardrail, exception and dry run behaves as specified."
