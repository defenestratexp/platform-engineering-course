#!/usr/bin/env bash
# Objective pass/fail for b2-k8s-crashloop. No self-grading.
#
# Asserts the SYMPTOM is gone AND the worker got its configuration: both replicas
# Ready, and LOG_LEVEL inside the container is non-empty. Either fix passes (point
# the reference at the key that exists, or add the key the reference expects).
# Marking the reference `optional: true` makes the pod start with LOG_LEVEL unset,
# which is hiding the fault, not fixing it - so it fails here.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"

require_kube
NS=drill-b2
assert_k8s_ready $NS orders-worker 2 "Pods are still not starting."

for v in QUEUE_URL LOG_LEVEL BATCH_SIZE; do
    val=$(kc -n $NS exec deploy/orders-worker -- printenv "$v" 2>/dev/null) || val=""
    [ -n "$val" ] || fail "the worker is running but $v is empty inside the container. The pod started; the config did not arrive."
done
pass "orders-worker is running with QUEUE_URL, LOG_LEVEL and BATCH_SIZE all set."
