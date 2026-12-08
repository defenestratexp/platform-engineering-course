#!/usr/bin/env bash
# l03 verify: runs your DORA calculator (work/dora, or a Go module in work/) on the
# sample and on seven more event sets in cases/, each built around an edge case, and
# compares every metric for every service and overall with the expected report.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3

W="$DRILL_DIR/work"
[ -d "$W" ] || fail "work/ does not exist. Run ./setup.sh first."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
if [ -f "$W/go.mod" ]; then
    require_cmd go
    info "building work/ with go build"
    cp -R "$W" "$T/src"
    ( cd "$T/src" && go build -o "$T/dora" . ) >"$T/build.out" 2>&1 \
        || { sed 's/^/    /' "$T/build.out" | head -15 >&2; fail "work/ does not build with go build."; }
    DORA="$T/dora"
elif [ -x "$W/dora" ]; then
    DORA="$W/dora"
else
    fail "no calculator: make work/dora executable, or put a Go main package (go.mod) in work/."
fi

python3 - "$DRILL_DIR" "$DORA" <<'PY'
import base64, json, subprocess, sys, zlib

DIR, DORA = sys.argv[1], sys.argv[2]
expected = json.loads(zlib.decompress(base64.b64decode(open(f"{DIR}/cases/expected.dat").read())))
expected = {"sample": json.load(open(f"{DIR}/sample/expected.json")), **expected}
ABOUT = {
    "sample": "the worked example in the README",
    "multi-commit": "deploys carrying several commits, a failed deploy retried, a redeploy, commits first shipped before the window, an unknown commit",
    "rollbacks": "rollback deploys, including a failed one, one of a deploy before the window, and one after the window ends",
    "hotfixes-incidents": "hotfix deploys, incidents caused by deploys, an unresolved incident, one that opened before the window, one on a service with no deploys",
    "timezones": "timestamps with UTC offsets, events just inside and just outside the window in local time, an incident spanning midnight",
    "duplicates-noise": "duplicate lines, blank lines, staging deploys, a commit timestamped after its deploy, a service only ever deployed to staging",
    "empty-window": "no events at all inside the window",
    "large": "five services and about two thousand events",
}
TOL = {"deployments": 0, "deploys_per_week": 0.011, "lead_time_hours_p50": 0.011,
       "time_to_restore_hours_p50": 0.011, "change_failure_rate": 0.0011, "rework_rate": 0.0011}
problems = []

def cmp(case, where, got, want):
    if not isinstance(got, dict):
        problems.append(f"{case}: {where} is missing or not an object"); return
    for k, tol in TOL.items():
        g, w = got.get(k, "<missing>"), want[k]
        if w is None or g is None or isinstance(g, (str, bool)):
            ok = g is None and w is None
        elif not isinstance(g, (int, float)):
            ok = False
        else:
            ok = abs(g - w) <= tol and (k != "deployments" or isinstance(g, int))
        if not ok:
            hint = f", want {w}" if case == "sample" else ""
            problems.append(f"{case}: {where}.{k} = {g}{hint}")

for case, want in expected.items():
    path = f"{DIR}/sample" if case == "sample" else f"{DIR}/cases/{case}"
    start, end = open(f"{path}/args").read().split()
    try:
        p = subprocess.run([DORA, path, start, end], capture_output=True, text=True, timeout=60)
    except subprocess.TimeoutExpired:
        problems.append(f"{case}: took longer than 60 seconds"); continue
    if p.returncode != 0:
        problems.append(f"{case}: exited {p.returncode}: {p.stderr.strip()[:200]}"); continue
    try:
        got = json.loads(p.stdout)
    except ValueError:
        problems.append(f"{case}: stdout is not JSON"); continue
    before = len(problems)
    if got.get("window") != want["window"]:
        problems.append(f"{case}: window is {got.get('window')}, want {want['window']}")
    gs = got.get("services") if isinstance(got.get("services"), dict) else {}
    if sorted(gs) != sorted(want["services"]):
        problems.append(f"{case}: services are {sorted(gs)}; every service named in any input file belongs in the report")
    for s, w in want["services"].items():
        if s in gs: cmp(case, f"services.{s}", gs[s], w)
    cmp(case, "overall", got.get("overall"), want["overall"])
    if len(problems) > before and case != "sample":
        problems.insert(before, f"{case} ({ABOUT[case]}):")

if problems:
    print(f"{sum(1 for p in problems if not p.endswith(':'))} mismatch(es):", file=sys.stderr)
    for p in problems[:50]:
        print(("  " if p.endswith(":") else "    - ") + p, file=sys.stderr)
    sys.exit(1)
PY
rc=$?
[ $rc = 0 ] || fail "the DORA report does not match on every case (list above)."
pass "your DORA calculator matches on every case, including rollbacks, hotfixes, duplicates and time zones."
