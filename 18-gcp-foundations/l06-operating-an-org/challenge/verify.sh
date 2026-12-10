#!/usr/bin/env bash
# l06 verify: compares work/answers.json with answers.dat (base64 of zlib-compressed JSON, so
# the answers aren't readable at a glance). Each wrong field is named; values are normalised
# (case, surrounding spaces, a trailing Z or seconds on the time).
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
[ -f "$DRILL_DIR/work/answers.json" ] || fail "work/answers.json is missing. Run ./setup.sh first."

python3 - "$DRILL_DIR" <<'PY'
import base64, json, re, sys, zlib
DIR = sys.argv[1]
want = json.loads(zlib.decompress(base64.b64decode(open(f"{DIR}/answers.dat").read())))
try:
    got = json.load(open(f"{DIR}/work/answers.json"))
    assert isinstance(got, dict)
except Exception as e:
    print(f"work/answers.json is not a JSON object: {e}", file=sys.stderr)
    sys.exit(1)

def norm(k, v):
    s = str(v).strip().lower()
    if k == "q1_time":
        s = s.replace(" ", "t")[:16] if re.match(r"\d{4}-\d\d-\d\d[t ]\d\d:\d\d", s) else s
    return s

wrong = [k for k in want if norm(k, got.get(k, "")) != norm(k, want[k])]
extra = [k for k in got if k not in want]
if extra:
    print(f"unknown field(s) in answers.json: {', '.join(extra)}", file=sys.stderr)
if wrong:
    print(f"{len(want) - len(wrong)} of {len(want)} answers right; wrong or missing: {', '.join(wrong)}", file=sys.stderr)
    sys.exit(1)
print(f"  all {len(want)} answers right")
PY
[ $? = 0 ] || fail "some answers don't match the evidence in logs/. Re-read the questions in README.md for the exact format."
pass "the investigation's answers match the audit logs."
