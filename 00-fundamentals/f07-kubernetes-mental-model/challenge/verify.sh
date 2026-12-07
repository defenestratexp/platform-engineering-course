#!/usr/bin/env bash
# f07 verify: the web app answers through its Service, the Deployment is fully
# rolled out, and the namespace's quota policy is untouched.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd jq
NS=f07

kc get namespace "$NS" >/dev/null 2>&1 || fail "namespace $NS does not exist. Run ./setup.sh first."

# 1. The quota is policy, not the bug.
hard=$(kc -n "$NS" get resourcequota f07-quota -o json 2>/dev/null | jq -cS '.spec.hard') \
    || fail "ResourceQuota f07-quota is gone. It is namespace policy: put it back (./teardown.sh && ./setup.sh) and fix the app instead."
want='{"limits.cpu":"1","limits.memory":"512Mi","pods":"6","requests.cpu":"500m","requests.memory":"256Mi"}'
[ "$hard" = "$want" ] || fail "ResourceQuota f07-quota was changed (now $hard). Leave the policy as it was."

# 2. The Deployment is fully rolled out at the requested size.
kc -n "$NS" get deploy web >/dev/null 2>&1 || fail "deployment web does not exist."
replicas=$(kc -n "$NS" get deploy web -o jsonpath='{.spec.replicas}')
[ "${replicas:-0}" -ge 2 ] || fail "deployment web must run at least 2 replicas (spec.replicas is ${replicas:-unset})."
kc -n "$NS" rollout status deploy/web --timeout=60s >/dev/null 2>&1 \
    || fail "deployment web is not fully rolled out. Look at: kubectl -n $NS rollout status deploy/web"
ready=$(k8s_ready_replicas "$NS" web)
[ "$ready" -ge "$replicas" ] || fail "deployment web has $ready of $replicas replicas ready."

# 3. The Service has ready endpoints.
kc -n "$NS" get svc web >/dev/null 2>&1 || fail "service web does not exist."
eps() {
    kc -n "$NS" get endpointslices -l kubernetes.io/service-name=web -o json \
        | jq '[.items[].endpoints[]? | select(.conditions.ready == true)] | length'
}
check_eps() { [ "$(eps)" -ge 1 ]; }
wait_for 30 check_eps || fail "service web has no ready endpoints. Compare what the Service selects with what the pods carry."

# 4. A request through the Service (the API server proxies it to an endpoint) gets the page.
body() { kc get --raw "/api/v1/namespaces/$NS/services/http:web:http/proxy/" 2>/dev/null; }
check_body() { body | grep -q 'hello from the web tier'; }
wait_for 30 check_body || fail "a request through service web did not return the web page."

pass "web answers through its Service and deployment web is fully ready"
