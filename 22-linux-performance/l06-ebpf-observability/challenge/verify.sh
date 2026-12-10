#!/usr/bin/env bash
# l06 verify: grades work/answers.json, the reading of the captured eBPF tool output in
# data/, against answers.dat. Names fields that are wrong; never says what is right.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
F="$DRILL_DIR/work/answers.json"
[ -f "$F" ] || fail "work/answers.json is missing. Run ./setup.sh first."

python3 - "$DRILL_DIR/answers.dat" "$F" <<'PY'
import base64, json, sys, zlib
want = json.loads(zlib.decompress(base64.b64decode(open(sys.argv[1]).read())))
try:
    got = json.load(open(sys.argv[2])); assert isinstance(got, dict)
except Exception as e:
    print(f"work/answers.json is not a JSON object: {e}", file=sys.stderr); sys.exit(1)
norm = lambda v: str(v if v is not None else "").strip().lower()
hints = {
    "exec_storm_parent": "the comm of a long-running process, as data/ps.txt shows it",
    "failed_open_path": "",
    "bimodal_disk": "",
    "slow_mode_bucket_usecs": "the lower bound of the bucket where the slow mode peaks, in microseconds",
    "runq_p99_bucket_usecs": "the lower bound of the bucket that contains the 99th percentile; add up the counts",
    "top_retrans_remote": "ip:port of the remote end with the most retransmits in total",
    "stable_probe": "one letter from data/probes.txt",
    "capabilities": "a list of capability names",
}
bad = []
for k, w in want.items():
    g = got.get(k)
    if k == "capabilities":
        gs = {("cap_" + norm(x)) if not norm(x).startswith("cap_") else norm(x) for x in (g if isinstance(g, list) else [])}
        ok = gs == set(w)
    elif isinstance(w, int):
        ok = isinstance(g, int) and not isinstance(g, bool) and g == w
    else:
        ok = norm(g) in w
    if not ok:
        bad.append(f"{k} = {g!r} is wrong" + (f" ({hints[k]})" if hints[k] else ""))
if bad:
    print(f"{len(bad)} of {len(want)} answers are wrong:", file=sys.stderr)
    for b in bad:
        print(f"    - {b}", file=sys.stderr)
    sys.exit(1)
PY
[ $? = 0 ] || fail "the reading of the captures doesn't match (list above)."
pass "all eight readings match the captures."
