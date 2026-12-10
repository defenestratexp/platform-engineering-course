#!/usr/bin/env bash
# l04 verify: grades work/commitments.json.
#   1. the existing commitment's coverage, utilization, savings and unused cost
#   2. for each fleet: the plan (checked against the answer key), a commitment level whose
#      savings are within 0.5% of the best possible for that plan, and the monthly savings
#      that level actually produces, recomputed here from data/
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3

F="$DRILL_DIR/work/commitments.json"
[ -f "$F" ] || fail "work/commitments.json is missing. Run ./setup.sh first."

python3 - "$DRILL_DIR" "$F" <<'PY'
import base64, csv, json, sys, zlib
DIR, F = sys.argv[1], sys.argv[2]
want = json.loads(zlib.decompress(base64.b64decode(open(f"{DIR}/answers.dat").read())))
P = json.load(open(f"{DIR}/data/pricing.json"))
p, H = P["on_demand_vcpu_hour_usd"], P["hours"]
use = {f: [int(r["vcpu"]) for r in csv.DictReader(open(f"{DIR}/data/{f}.csv"))] for f in ("web", "batch", "ci")}
try:
    got = json.load(open(F))
    assert isinstance(got, dict)
except Exception as e:
    print(f"work/commitments.json is not a JSON object: {e}", file=sys.stderr); sys.exit(1)
problems = []
num = lambda x: isinstance(x, (int, float)) and not isinstance(x, bool)
obj = lambda x: x if isinstance(x, dict) else {}
close = lambda g, w, a, r: num(g) and abs(g - w) <= max(a, abs(w) * r)

ge = obj(got.get("existing"))
for k, (a, r) in {"coverage_pct": (0.1, 0), "utilization_pct": (0.1, 0),
                  "savings_usd": (1, 0.005), "unused_commitment_usd": (1, 0.005)}.items():
    if not close(ge.get(k), want["existing"][k], a, r):
        problems.append(f"existing.{k} = {ge.get(k)} is wrong")

PLANS = {"resource-1y", "resource-3y", "spend-1y", "spend-3y", "spot", "none"}
def discount(plan):
    kind, term = plan.split("-")
    return P["resource_based_discount" if kind == "resource" else "spend_based_discount"][term]
def savings(u, k, d):
    return sum(min(x, k) for x in u) * p - k * H * p * (1 - d)

gf = obj(got.get("fleets"))
for fleet, w in want["fleets"].items():
    g = obj(gf.get(fleet))
    plan = g.get("plan")
    if plan not in PLANS:
        problems.append(f"fleets.{fleet}.plan must be one of {sorted(PLANS)}"); continue
    if plan != w["plan"]:
        problems.append(f"fleets.{fleet}.plan is not the right instrument for this fleet (read data/plans.md again)"); continue
    k = g.get("commit_vcpu")
    if not (isinstance(k, int) and not isinstance(k, bool) and k >= 0):
        problems.append(f"fleets.{fleet}.commit_vcpu must be a whole number of vCPUs >= 0"); continue
    u = use[fleet]
    if plan in ("spot", "none"):
        if k != 0:
            problems.append(f"fleets.{fleet}.commit_vcpu should be 0 for a {plan} plan")
        s = (sum(u) * p - sum(u) * (1 + P["spot_rerun_overhead"]) * p * (1 - P["spot_discount"])) if plan == "spot" else 0.0
    else:
        d = discount(plan)
        best = savings(u, w["commit_vcpu"], d)
        s = savings(u, k, d)
        if s < best - abs(best) * 0.005:
            problems.append(f"fleets.{fleet}.commit_vcpu = {k} saves noticeably less than the best level for {plan}")
    if not close(g.get("monthly_savings_usd"), s, 1, 0.005):
        problems.append(f"fleets.{fleet}.monthly_savings_usd = {g.get('monthly_savings_usd')} is not what that plan saves")

if problems:
    print(f"{len(problems)} problem(s):", file=sys.stderr)
    for x in problems:
        print(f"    - {x}", file=sys.stderr)
    sys.exit(1)
PY
[ $? = 0 ] || fail "the commitment plan does not hold up (list above)."
pass "coverage, utilization and every fleet's plan hold up."
