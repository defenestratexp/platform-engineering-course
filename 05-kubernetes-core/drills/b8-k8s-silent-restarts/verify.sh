#!/usr/bin/env bash
# Objective pass/fail for b8-k8s-silent-restarts. No self-grading.
#
# Asserts the SYMPTOM is gone: the cache-warmer pod warms the FULL cache and then
# stays up, with no restarts, for about 45 seconds. Any viable fix passes.
#
# It also asserts the container still runs with a memory limit. Removing the
# limit altogether (deleting the namespace's LimitRange, say) stops the kills by
# letting one pod take the node's memory - that trades a restart loop for a
# noisy-neighbour outage. Shrinking the cache below what product asked for fails too.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"

require_kube
NS=drill-b8
kc -n $NS get deploy cache-warmer >/dev/null 2>&1 || unrunnable "deployment $NS/cache-warmer is gone - run ./setup.sh."
kc -n $NS rollout status deploy/cache-warmer --timeout=120s >/dev/null 2>&1 \
    || fail "the cache-warmer rollout has not finished."

pod() {
    kc -n $NS get pods -l app.kubernetes.io/name=cache-warmer --field-selector=status.phase=Running --no-headers \
        -o custom-columns=N:.metadata.name,D:.metadata.deletionTimestamp 2>/dev/null \
        | awk '$2=="<none>"{print $1; exit}'
}
wait_for 60 test -n "$(pod)" || true
P=$(pod); [ -n "$P" ] || fail "no running cache-warmer pod."

lim=$(kc -n $NS get pod "$P" -o jsonpath='{.spec.containers[0].resources.limits.memory}')
[ -n "$lim" ] || fail "the cache-warmer container now runs with NO memory limit. Size the limit; don't remove it."

restarts() { kc -n $NS get pod "$P" -o jsonpath='{.status.containerStatuses[0].restartCount}' 2>/dev/null; }
R0=$(restarts)
warmed() { kc -n $NS logs "$P" 2>/dev/null | grep -q 'cache warmed: '; }
wait_for 90 warmed || fail "pod $P never finished warming its cache. Last state: $(kc -n $NS get pod "$P" -o jsonpath='{.status.containerStatuses[0].lastState.terminated.reason}')"
mb=$(kc -n $NS logs "$P" 2>/dev/null | sed -n 's/.*cache warmed: \([0-9]*\) MB.*/\1/p' | tail -n1)
[ "${mb:-0}" -ge 96 ] || fail "the cache warmed to ${mb:-0} MB. Product asked for 96 MB; shrinking it is not the fix."

info "cache warmed with a $lim limit; watching for 45s..."
for i in $(seq 1 15); do
    sleep 3
    [ "$(restarts)" = "$R0" ] || fail "cache-warmer restarted during the watch (last state: $(kc -n $NS get pod "$P" -o jsonpath='{.status.containerStatuses[0].lastState.terminated.reason}'))."
done
pass "cache-warmer warms ${mb} MB and stays up, inside a ${lim} memory limit."
