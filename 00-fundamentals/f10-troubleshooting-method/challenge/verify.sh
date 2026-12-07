#!/usr/bin/env bash
# f10 verify: the quotes service is healthy and serves the quote from its
# ConfigMap through the Service, without the workload being given more access
# than it needs.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=f10
SA="system:serviceaccount:$NS:quotes"

kc get namespace "$NS" >/dev/null 2>&1 || fail "namespace $NS does not exist. Run ./setup.sh first."
kc -n "$NS" get deploy quotes >/dev/null 2>&1 || fail "deployment quotes does not exist."

sa=$(kc -n "$NS" get deploy quotes -o jsonpath='{.spec.template.spec.serviceAccountName}')
[ "$sa" = quotes ] || fail "deployment quotes must keep running as service account 'quotes' (it runs as '${sa:-default}')."

kc -n "$NS" rollout status deploy/quotes --timeout=90s >/dev/null 2>&1 \
    || fail "deployment quotes is not fully rolled out and ready."
assert_k8s_ready "$NS" quotes 1 "the pod is not Ready."

# The answer must be the quote that is in the ConfigMap right now.
want=$(kc -n "$NS" get configmap quotes-data -o jsonpath='{.data.quote}' 2>/dev/null)
[ -n "$want" ] || fail "configmap quotes-data has no 'quote' key; the content is not the problem, leave it as it was."
body() { kc get --raw "/api/v1/namespaces/$NS/services/http:quotes:http/proxy/" 2>/dev/null; }
check_body() { [ "$(body)" = "$want" ]; }
wait_for 30 check_body || fail "GET / through service quotes did not return the quote from configmap quotes-data."

# Least privilege: the fix must not hand the workload broad access.
can() { kc auth can-i --as="$SA" "$@" 2>/dev/null | grep -qx yes; }
can get configmaps/quotes-data -n "$NS" || fail "service account quotes cannot read configmap quotes-data (how is it working?)."
for check in "get secrets -n $NS" "list configmaps -n $NS" "create pods -n $NS" \
             "get configmaps -n kube-system" "get configmaps/quotes-settings -n $NS"; do
    # shellcheck disable=SC2086
    if can $check; then
        fail "service account quotes can '$check'. It only needs to read configmap quotes-data."
    fi
done

pass "quotes is healthy, serves its quote through the Service, with least privilege"
