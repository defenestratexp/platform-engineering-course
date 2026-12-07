#!/usr/bin/env bash
# Objective pass/fail for b6-k8s-hardening-timeouts. No self-grading.
#
# Asserts the SYMPTOM is gone: web reaches inventory BY SERVICE NAME and gets
# HTTP 200, from web's own pod. Any viable policy fix passes.
#
# It also asserts the hardening still holds, because deleting the policies (or
# writing an allow-all) clears the symptom by undoing the security work:
#   - a pod in another namespace still cannot reach inventory (ingress isolation)
#   - web still cannot reach a service it has no reason to call (egress isolation)
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"

require_kube
NS=drill-b6
assert_k8s_ready $NS inventory 2 "inventory should have both replicas Ready."
assert_k8s_ready $NS web 1 "Run ./setup.sh if the environment is gone."
assert_k8s_ready $NS-ledger ledger 1 "The ledger team's deployment is part of the drill; leave it running."

code_from() { # <ns> <deploy> <url>
    kc -n "$1" exec deploy/"$2" -- curl -s -o /dev/null -w '%{http_code}' --max-time 4 "$3" 2>/dev/null
}

web_ok() { [ "$(code_from $NS web http://inventory/)" = 200 ]; }
wait_for 40 web_ok || fail "web still cannot get HTTP 200 from http://inventory/ ($(kc -n $NS logs deploy/web --tail 1 2>/dev/null))."

[ "$(code_from $NS-ledger ledger http://inventory.$NS.svc.cluster.local/)" = 200 ] \
    && fail "web reaches inventory now, but so does a pod in another namespace (drill-b6-ledger). The hardening is gone; inventory should accept web only."

[ "$(code_from $NS web http://ledger.$NS-ledger.svc.cluster.local/)" = 200 ] \
    && fail "web can now reach the ledger service in another namespace. Its egress should be limited to what it needs."

log_ok() { kc -n $NS logs deploy/web --tail 1 2>/dev/null | grep -q 'inventory ok'; }
wait_for 20 log_ok || fail "web's own log still does not report inventory ok."
pass "web reaches inventory by name, and the namespace is still locked down both ways."
