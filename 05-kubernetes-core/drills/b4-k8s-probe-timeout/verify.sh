#!/usr/bin/env bash
# Objective pass/fail for b4-k8s-probe-timeout. No self-grading.
#
# Asserts the SYMPTOM is gone UNDER THE SAME LOAD: for about 60 seconds the
# pricing-api pod stays Ready on every sample and does not restart, while
# storefront-traffic keeps its 4 replicas. Any viable fix passes - a probe that
# tolerates the latency the app actually has, or an app that answers health checks
# without queueing behind real work. Turning the traffic off is not a fix.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"

require_kube
NS=drill-b4
APP=app.kubernetes.io/name=pricing-api

assert_k8s_ready $NS storefront-traffic 4 "The customer traffic is part of the drill; put it back to 4 replicas."
kc -n $NS rollout status deploy/pricing-api --timeout=180s >/dev/null 2>&1 \
    || fail "the pricing-api rollout has not finished. Wait for it, or check why the new pod is not becoming Ready."
wait_for 90 check_k8s_ready $NS pricing-api 1 || fail "pricing-api has no Ready pod at all."

# The pod to watch: running and NOT terminating. During a rollout the old pod is
# still Running while it shuts down, and it goes NotReady by design.
pod() {
    kc -n $NS get pods -l $APP --field-selector=status.phase=Running --no-headers \
        -o custom-columns=N:.metadata.name,D:.metadata.deletionTimestamp 2>/dev/null \
        | awk '$2=="<none>"{print $1; exit}'
}
restarts() { kc -n $NS get pod "$1" -o jsonpath='{.status.containerStatuses[0].restartCount}' 2>/dev/null; }
ready() { [ "$(kc -n $NS get pod "$1" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)" = True ]; }

info "watching pricing-api for 60s under load..."
P=$(pod); [ -n "$P" ] || fail "no running pricing-api pod."
R0=$(restarts "$P")
for i in $(seq 1 30); do
    ready "$P" || fail "pricing-api went NotReady during the watch (sample $i of 30). Still flapping under load."
    sleep 2
done
R1=$(restarts "$P")
[ "$R1" = "$R0" ] || fail "pricing-api restarted during the watch ($R0 -> $R1)."
check_k8s_ready $NS storefront-traffic 4 || fail "storefront-traffic dropped below 4 replicas during the watch."
pass "pricing-api stayed Ready for 60s under load with no restarts."
