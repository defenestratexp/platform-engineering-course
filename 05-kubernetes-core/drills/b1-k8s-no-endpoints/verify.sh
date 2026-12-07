#!/usr/bin/env bash
# Objective pass/fail for b1-k8s-no-endpoints. No self-grading.
#
# Asserts the SYMPTOM is gone: checkout reaches orders-api THROUGH THE SERVICE NAME
# and gets HTTP 200. Any viable fix passes (fix the selector, or relabel the pods).
# Calling a pod IP directly does not pass, because the check goes through the Service.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"

require_kube
NS=drill-b1
assert_k8s_ready $NS orders-api 2 "orders-api itself should still have both replicas Ready."
assert_k8s_ready $NS checkout 1 "Run ./setup.sh if the environment is gone."

ready_endpoints() {
    kc -n $NS get endpointslices -l kubernetes.io/service-name=orders-api \
        -o jsonpath='{range .items[*].endpoints[?(@.conditions.ready==true)]}{.addresses[0]}{"\n"}{end}' 2>/dev/null \
        | grep -c . | grep -qv '^0$'
}
wait_for 30 ready_endpoints || fail "the orders-api Service still has no ready endpoints behind it."

through_service() {
    [ "$(kc -n $NS exec deploy/checkout -- curl -s -o /dev/null -w '%{http_code}' --max-time 3 http://orders-api/ 2>/dev/null)" = 200 ]
}
wait_for 30 through_service || fail "checkout still cannot get HTTP 200 from http://orders-api/."
pass "checkout reaches orders-api through the Service and gets HTTP 200."
