#!/usr/bin/env bash
# l05 verify: runs tools/pipecheck.py over work/ (structure of cloudbuild.yaml,
# clouddeploy.yaml, skaffold.yaml and cleanup-policy.json, and the platform rules in the
# README), then compares what the cleanup policy would delete from data/images.json with what
# the retention rules require. Nothing is built or deployed: this checks configuration, not
# execution.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 -c 'import yaml' 2>/dev/null || unrunnable "PyYAML is required (pip install --user pyyaml, or your distro's python3-yaml)."
[ -f "$DRILL_DIR/work/cloudbuild.yaml" ] || fail "work/ is missing. Run ./setup.sh first."

python3 "$DRILL_DIR/tools/pipecheck.py" "$DRILL_DIR/work" >&2
rc=$?
[ $rc = 2 ] && unrunnable "pipecheck could not run."
[ $rc = 0 ] || fail "the configs break the structure or platform rules above."

python3 - "$DRILL_DIR" <<'PY'
import datetime as dt, json, sys
DIR = sys.argv[1]
sys.path.insert(0, f"{DIR}/tools")
import pipecheck
c = pipecheck.Checker(f"{DIR}/work")
got = c.simulate(c.cleanup())
data = json.load(open(f"{DIR}/data/images.json"))
now = dt.datetime.fromisoformat(data["now"].replace("Z", "+00:00"))
want = set()
for pkg, vs in data["packages"].items():
    newest = sorted(vs, key=lambda v: v["createTime"], reverse=True)[:5]
    for v in vs:
        age = now - dt.datetime.fromisoformat(v["createTime"].replace("Z", "+00:00"))
        if v in newest or any(t.startswith("release-") for t in v["tags"]):
            continue
        if (not v["tags"] and age > dt.timedelta(days=14)) or age > dt.timedelta(days=90):
            want.add(f"{pkg}@{v['version']}")
wrongly_deleted, kept = got - want, want - got
if wrongly_deleted or kept:
    print(f"cleanup policy: deletes {len(wrongly_deleted)} version(s) the rules keep and keeps {len(kept)} the rules delete", file=sys.stderr)
    for d in sorted(wrongly_deleted)[:5]:
        print(f"    - would delete {d}", file=sys.stderr)
    for d in sorted(kept)[:5]:
        print(f"    - would keep {d}", file=sys.stderr)
    sys.exit(1)
print(f"  cleanup deletes exactly the {len(want)} versions the retention rules allow")
PY
[ $? = 0 ] || fail "the cleanup policy doesn't implement the retention rules. Run python3 tools/pipecheck.py -v to list what it deletes."
pass "build, delivery pipeline, Skaffold config and cleanup policy meet the platform rules."
