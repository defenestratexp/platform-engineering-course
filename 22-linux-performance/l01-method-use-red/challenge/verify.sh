#!/usr/bin/env bash
# l01 verify: grades work/answer.json against the incident setup.sh started: the
# saturated resource, the process name responsible, and the cgroup interface file that
# proves it. It does not tell you which field is wrong beyond what the messages say.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3

S="$DRILL_DIR/work/box/scenario.dat"
F="$DRILL_DIR/work/answer.json"
[ -f "$S" ] || fail "no incident is running. Run ./setup.sh first."
[ -f "$F" ] || fail "work/answer.json is missing. Run ./setup.sh first."

python3 - "$S" "$F" <<'PY'
import base64, json, sys, zlib
sc = json.loads(zlib.decompress(base64.b64decode(open(sys.argv[1]).read())))
try:
    got = json.load(open(sys.argv[2]))
    assert isinstance(got, dict)
except Exception as e:
    print(f"work/answer.json is not a JSON object: {e}", file=sys.stderr); sys.exit(1)
norm = lambda v: str(v or "").strip().lower()
evidence_ok = {"cpu": {"cpu.stat", "cpu.pressure"},
               "pids": {"pids.events", "pids.current", "pids.peak"}}
problems = []
res = norm(got.get("resource"))
if res not in {"cpu", "memory", "disk", "network", "pids"}:
    problems.append("resource must be one of cpu, memory, disk, network, pids")
elif res != sc["fault"]:
    problems.append(f"resource: '{res}' is not the resource that is saturated (USE: check errors and saturation of every resource, limits included)")
cul = norm(got.get("culprit"))
if not cul:
    problems.append("culprit is empty")
elif cul != sc["culprit"]:
    problems.append(f"culprit: '{cul}' is not the process name responsible (the biggest number in top is not automatically the cause)")
ev = norm(got.get("evidence")).rsplit("/", 1)[-1]
if not ev:
    problems.append("evidence is empty")
elif res == sc["fault"] and ev not in evidence_ok[sc["fault"]]:
    problems.append(f"evidence: '{ev}' is not a cgroup file of the container that proves that resource is saturated")
if problems:
    print(f"{len(problems)} problem(s):", file=sys.stderr)
    for p in problems:
        print(f"    - {p}", file=sys.stderr)
    sys.exit(1)
PY
[ $? = 0 ] || fail "the diagnosis does not match the incident (list above)."
pass "resource, culprit and evidence all match this incident. Run ./setup.sh again for another one."
