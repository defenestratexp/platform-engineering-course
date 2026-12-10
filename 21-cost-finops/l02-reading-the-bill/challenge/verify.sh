#!/usr/bin/env bash
# l02 verify: grades work/answers.json, the explanation of the November bill, against the
# answers computed from data/billing_export.jsonl. Money within $1 (or 0.05% for large
# totals), percentages within 0.1 points. The two causes are checked as a set: the
# service, whether usage or rate changed, the team that owns the fix, and the amount.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3

F="$DRILL_DIR/work/answers.json"
[ -f "$F" ] || fail "work/answers.json is missing. Run ./setup.sh first."

python3 - "$DRILL_DIR" "$F" <<'PY'
import base64, json, sys, zlib
DIR, F = sys.argv[1], sys.argv[2]
want = json.loads(zlib.decompress(base64.b64decode(open(f"{DIR}/answers.dat").read())))
try:
    got = json.load(open(F))
    assert isinstance(got, dict)
except Exception as e:
    print(f"work/answers.json is not a JSON object: {e}", file=sys.stderr); sys.exit(1)
problems = []
num = lambda x: isinstance(x, (int, float)) and not isinstance(x, bool)
money_ok = lambda g, w: num(g) and abs(g - w) <= max(1.0, abs(w) * 0.0005)
obj = lambda x: x if isinstance(x, dict) else {}

for m, w in want["months"].items():
    g = obj(obj(got.get("months")).get(m))
    for k in ("gross", "credits", "net"):
        if not money_ok(g.get(k), w[k]):
            hint = " (credits are negative amounts)" if k == "credits" and num(g.get(k)) and g[k] > 0 else ""
            problems.append(f"months.{m}.{k} = {g.get(k)} is wrong{hint}")
for k in ("net_change_pct", "net_per_day_change_pct"):
    g = got.get(k)
    if not (num(g) and abs(g - want[k]) <= 0.1):
        problems.append(f"{k} = {g} is wrong (a percentage: 12.5 means +12.5%)")
for m, w in want["credits_by_type"].items():
    g = obj(obj(got.get("credits_by_type")).get(m))
    if sorted(g) != sorted(w):
        problems.append(f"credits_by_type.{m} has types {sorted(g)}; that is not the set of credit types in {m}")
        continue
    for t, a in w.items():
        if not money_ok(g[t], a):
            problems.append(f"credits_by_type.{m}.{t} = {g[t]} is wrong")
if not money_ok(got.get("unattributed_net_2026_11"), want["unattributed_net_2026_11"]):
    problems.append(f"unattributed_net_2026_11 = {got.get('unattributed_net_2026_11')} is wrong")

cs = got.get("causes")
if not (isinstance(cs, list) and len(cs) == 2 and all(isinstance(c, dict) for c in cs)):
    problems.append("causes must be a list of exactly two objects")
else:
    wmap = {c["service"]: c for c in want["causes"]}
    gsvc = [c.get("service") for c in cs]
    right = [s for s in gsvc if s in wmap]
    if len(set(right)) != 2:
        problems.append(f"causes: {len(set(right))} of the two services you named explain the increase "
                        "(rank services by the change in net cost, not gross)")
    for c in cs:
        w = wmap.get(c.get("service"))
        if not w:
            continue
        s = c["service"]
        if c.get("kind") not in ("usage", "rate"):
            problems.append(f"causes[{s}].kind must be usage or rate")
        elif c["kind"] != w["kind"]:
            problems.append(f"causes[{s}].kind is wrong: look at what moved, the quantity used or the price paid for it")
        if c.get("team") != w["team"]:
            problems.append(f"causes[{s}].team is wrong")
        if not money_ok(c.get("net_change_usd"), w["net_change_usd"]):
            problems.append(f"causes[{s}].net_change_usd = {c.get('net_change_usd')} is wrong")

if problems:
    print(f"{len(problems)} problem(s):", file=sys.stderr)
    for p in problems[:30]:
        print(f"    - {p}", file=sys.stderr)
    sys.exit(1)
PY
[ $? = 0 ] || fail "the explanation of the bill does not match (list above)."
pass "totals, credits, causes and owners all match: November is explained."
