#!/usr/bin/env bash
# l03 verify: the nightly-report Job completed, doing its full 160 MB of scratch work,
# in a pod that was never OOM-killed, under the memory tier's unchanged 128Mi ceiling; and
# work/answers.json names what killed it and the memory.stat counter it was charged to.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd jq
require_cmd python3
NS=m22-l03

kc get namespace "$NS" >/dev/null 2>&1 || fail "namespace $NS does not exist. Run ./setup.sh first."

# 1. The answers.
F="$DRILL_DIR/work/answers.json"
[ -f "$F" ] || fail "work/answers.json is missing. Run ./setup.sh first."
python3 - "$DRILL_DIR/answers.dat" "$F" <<'PY' || fail "work/answers.json: see above."
import base64, json, sys, zlib
want = json.loads(zlib.decompress(base64.b64decode(open(sys.argv[1]).read())))
try:
    got = json.load(open(sys.argv[2])); assert isinstance(got, dict)
except Exception as e:
    print(f"not a JSON object: {e}", file=sys.stderr); sys.exit(1)
bad = [k for k in want if str(got.get(k, "")).strip().lower() not in want[k]]
for k in bad:
    print(f"    - {k} = {got.get(k)!r} is wrong", file=sys.stderr)
sys.exit(1 if bad else 0)
PY

# 2. Policy unchanged.
lr=$(kc -n "$NS" get limitrange m22-l03-tier -o json 2>/dev/null | jq -cS '.spec.limits') \
    || fail "LimitRange m22-l03-tier is gone. It is the platform's memory tier: put it back."
[ "$lr" = '[{"default":{"memory":"128Mi"},"defaultRequest":{"memory":"64Mi"},"max":{"memory":"128Mi"},"type":"Container"}]' ] \
    || fail "LimitRange m22-l03-tier was changed. The 128Mi ceiling is not yours to move."

# 3. The Job finished.
kc -n "$NS" get job nightly-report >/dev/null 2>&1 || fail "job nightly-report does not exist."
uid=$(kc -n "$NS" get job nightly-report -o jsonpath='{.metadata.uid}')
jobpods() { kc -n "$NS" get pods -l "batch.kubernetes.io/controller-uid=$uid" -o json | jq -c '{items: [.items[] | select(.metadata.deletionTimestamp == null)]}'; }
restarting() { jobpods | jq -r '[.items[] | select(.status.phase!="Succeeded") | select(any(.status.containerStatuses[]?; .restartCount > 0 or .lastState.terminated.reason == "OOMKilled")) | .metadata.name] | join(" ")'; }
complete() { kc -n "$NS" get job nightly-report -o json | jq -e 'any(.status.conditions[]?; .type=="Complete" and .status=="True")' >/dev/null; }
info "waiting up to 120s for job nightly-report to complete..."
deadline=$(( SECONDS + 120 ))
until complete; do
    r=$(restarting)
    [ -z "$r" ] || fail "job nightly-report's pod keeps restarting: $r. kubectl -n $NS get pods; kubectl -n $NS describe pod $r"
    [ $SECONDS -lt $deadline ] || fail "job nightly-report has not completed after 120s. kubectl -n $NS get pods; kubectl -n $NS describe job nightly-report"
    sleep 3
done

# 4. The pod that succeeded did the full work, with a memory limit, and was never OOM-killed.
pods=$(jobpods)
ok=$(echo "$pods" | jq -c '[.items[] | select(.status.phase=="Succeeded")][0] // empty')
[ -n "$ok" ] || fail "no Succeeded pod found for job nightly-report."
name=$(echo "$ok" | jq -r .metadata.name)
oom=$(echo "$ok" | jq -r '[.status.containerStatuses[] | select(.lastState.terminated.reason=="OOMKilled")] | length')
restarts=$(echo "$ok" | jq '[.status.containerStatuses[].restartCount] | add')
[ "$oom" = 0 ] && [ "$restarts" = 0 ] \
    || fail "pod $name finished, but only after $restarts restart(s) (OOMKilled: $oom). Run the Job so it succeeds first time."
lim=$(echo "$ok" | jq -r '.spec.containers[] | select(.name=="report") | .resources.limits.memory // empty')
[ -n "$lim" ] || fail "the report container has no memory limit."
line=$(kc -n "$NS" logs "$name" -c report 2>/dev/null | grep 'report done' | tail -1)
bytes=$(echo "$line" | sed -n 's/.*scratch_bytes=\([0-9]*\).*/\1/p')
[ -n "$bytes" ] || fail "pod $name's log has no 'report done' line."
[ "$bytes" -ge $((160 * 1024 * 1024)) ] \
    || fail "the report spilled only $bytes bytes; it has to do its full 160 MB. Don't shrink the work."
pass "nightly-report completed its full run first time under a $lim limit, and the diagnosis is right."
