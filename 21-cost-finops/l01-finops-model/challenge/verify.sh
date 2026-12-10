#!/usr/bin/env bash
# l01 verify: grades work/showback.json against the showback computed from data/ with the
# rules in README.md (fully loaded cost, unit cost, the change in total spend, a verdict per
# team). Money within $1, unit costs within 0.5%, percentages within 0.1 points.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3

F="$DRILL_DIR/work/showback.json"
[ -f "$F" ] || fail "work/showback.json is missing. Run ./setup.sh first."

python3 - "$DRILL_DIR" "$F" <<'PY'
import base64, json, sys, zlib
DIR, F = sys.argv[1], sys.argv[2]
want = json.loads(zlib.decompress(base64.b64decode(open(f"{DIR}/answers.dat").read())))
try:
    got = json.load(open(F))
    assert isinstance(got, dict)
except Exception as e:
    print(f"work/showback.json is not a JSON object: {e}", file=sys.stderr); sys.exit(1)
problems = []
def num(x): return isinstance(x, (int, float)) and not isinstance(x, bool)

for sect, tol_abs, tol_rel in (("fully_loaded", 1.0, 0.0), ("unit_cost", 0.0, 0.005)):
    g = got.get(sect) if isinstance(got.get(sect), dict) else {}
    for m, teams in want[sect].items():
        gm = g.get(m) if isinstance(g.get(m), dict) else {}
        for t, w in teams.items():
            v = gm.get(t)
            if not num(v):
                problems.append(f"{sect}.{m}.{t} is missing or not a number"); continue
            if abs(v - w) > max(tol_abs, tol_rel * abs(w)):
                problems.append(f"{sect}.{m}.{t} = {v} is wrong")
v = got.get("total_change_pct")
if not num(v) or abs(v - want["total_change_pct"]) > 0.1:
    problems.append(f"total_change_pct = {v} is wrong (a percentage, e.g. 12.5 for +12.5%)")
gv = got.get("verdicts") if isinstance(got.get("verdicts"), dict) else {}
wrong = [t for t, w in want["verdicts"].items() if gv.get(t) != w]
bad_vals = [t for t in want["verdicts"] if gv.get(t) not in ("improving", "flat", "worsening")]
if bad_vals:
    problems.append(f"verdicts for {', '.join(bad_vals)} must be improving, flat or worsening")
elif wrong:
    problems.append(f"{len(wrong)} verdict(s) are wrong")

if problems:
    print(f"{len(problems)} problem(s):", file=sys.stderr)
    for p in problems[:30]:
        print(f"    - {p}", file=sys.stderr)
    sys.exit(1)
PY
[ $? = 0 ] || fail "the showback does not match (list above)."
pass "fully loaded costs, unit costs and verdicts all match."
