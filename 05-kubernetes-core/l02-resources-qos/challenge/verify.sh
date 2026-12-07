#!/usr/bin/env bash
# l02 verify: every ledger Deployment is fully Ready at its size, nothing restarts over an
# observation window, api is Guaranteed QoS, indexer becomes Ready within 30s of starting,
# and the namespace policy is untouched.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd jq
NS=m05-l02
WINDOW=${L02_WINDOW:-45}

kc get namespace "$NS" >/dev/null 2>&1 || fail "namespace $NS does not exist. Run ./setup.sh first."

# 1. Policy is not the bug.
hard=$(kc -n "$NS" get resourcequota m05-l02-quota -o json 2>/dev/null | jq -cS '.spec.hard') \
    || fail "ResourceQuota m05-l02-quota is gone. It is platform policy: put it back (./teardown.sh && ./setup.sh) and fix the workloads."
want='{"limits.cpu":"2","limits.memory":"768Mi","pods":"8","requests.cpu":"1","requests.memory":"768Mi"}'
[ "$hard" = "$want" ] || fail "ResourceQuota m05-l02-quota was changed (now $hard). Leave the policy as it was."
lr=$(kc -n "$NS" get limitrange m05-l02-defaults -o json 2>/dev/null | jq -cS '.spec.limits') \
    || fail "LimitRange m05-l02-defaults is gone. It is platform policy: put it back."
want_lr='[{"default":{"cpu":"50m","memory":"64Mi"},"defaultRequest":{"cpu":"25m","memory":"32Mi"},"type":"Container"}]'
[ "$lr" = "$want_lr" ] || fail "LimitRange m05-l02-defaults was changed. Leave the policy as it was."

# 2. Each Deployment is at its required size and fully rolled out.
for spec in api:2 indexer:1 batch:2; do
    d=${spec%%:*}; want_n=${spec##*:}
    kc -n "$NS" get deploy "$d" >/dev/null 2>&1 || fail "deployment $d is missing."
    n=$(kc -n "$NS" get deploy "$d" -o jsonpath='{.spec.replicas}')
    [ "${n:-0}" -eq "$want_n" ] || fail "deployment $d must run $want_n replica(s); spec.replicas is ${n:-unset}."
    kc -n "$NS" rollout status "deploy/$d" --timeout=120s >/dev/null 2>&1 \
        || fail "deployment $d is not fully rolled out. Look at: kubectl -n $NS rollout status deploy/$d (and the ReplicaSet's events)"
done

pods_json() { kc -n "$NS" get pods -o json | jq -c '[.items[] | select(.metadata.deletionTimestamp == null)]'; }

# 3. Every memory-holding container keeps a memory limit (the LimitRange also guarantees one).
p=$(pods_json)
nolimit=$(echo "$p" | jq -r '[.[] | .metadata.name as $n | .spec.containers[] | select(.resources.limits.memory == null) | $n] | unique | join(" ")')
[ -z "$nolimit" ] || fail "containers without a memory limit in: $nolimit"

# 4. api is Guaranteed.
bad=$(echo "$p" | jq -r '[.[] | select(.metadata.labels.app=="api") | select(.status.qosClass != "Guaranteed") | "\(.metadata.name)=\(.status.qosClass)"] | join(" ")')
[ -z "$bad" ] || fail "api pods must be QoS class Guaranteed: $bad"

# 5. indexer became Ready within 30s of its container starting.
idx=$(echo "$p" | jq -c '[.[] | select(.metadata.labels.app=="indexer")][0]')
started=$(echo "$idx" | jq '.status.containerStatuses[0].state.running.startedAt // empty | fromdateiso8601')
readyat=$(echo "$idx" | jq '.status.conditions[] | select(.type=="Ready" and .status=="True") | .lastTransitionTime | fromdateiso8601')
[ -n "$started" ] && [ -n "$readyat" ] || fail "indexer pod is not running and Ready."
took=$(( readyat - started ))
info "indexer became Ready ${took}s after its container started"
[ "$took" -le 30 ] || fail "indexer took ${took}s to become Ready after starting; the requirement is 30s."

# 6. Nothing restarts, and no pod is replaced, over the window.
snapshot() {
    pods_json | jq -r '.[] | "\(.metadata.uid) \(.metadata.name) \([.status.containerStatuses[]?.restartCount] | add) \([.status.conditions[]? | select(.type=="Ready") | .status] | first)"' | sort
}
before=$(snapshot)
restarts=$(echo "$before" | awk '$3 != 0 {print $2"("$3")"}' | xargs)
[ -z "$restarts" ] || fail "containers have restarted: $restarts. A fresh pod after your fix should show 0 restarts."
info "watching for restarts for ${WINDOW}s ..."
sleep "$WINDOW"
after=$(snapshot)
[ "$before" = "$after" ] || fail "pods restarted, were replaced, or changed readiness during the ${WINDOW}s window:
before:
$before
after:
$after"
notready=$(echo "$after" | awk '$4 != "True" {print $2}' | xargs)
[ -z "$notready" ] || fail "pods not Ready: $notready"
oom=$(pods_json | jq -r '[.[] | select(any(.status.containerStatuses[]?; .lastState.terminated.reason == "OOMKilled")) | .metadata.name] | join(" ")')
[ -z "$oom" ] || fail "OOMKilled containers: $oom"

pass "ledger stack is Ready and stable, api is Guaranteed, indexer starts in ${took}s, policy unchanged"
