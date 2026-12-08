#!/usr/bin/env bash
# l04 verify: checks the hardened namespace from the outside.
#
#   admission  the namespace still enforces Pod Security "restricted"; all four
#              Deployments have a ready pod
#   pods       no container can write to its root filesystem; none runs as UID 0;
#              frontend, api and worker have no ServiceAccount token mounted
#   function   the edge reaches the frontend page; the worker keeps fetching from the api;
#              the api keeps its access log; the syncer picks up a ConfigMap change
#              through the Kubernetes API
#   network    every flow not in the contract fails: edge -> api, another edge pod ->
#              frontend, frontend -> api, syncer -> api, worker -> outside, and a brand-new
#              pod in the namespace can resolve DNS but reach nothing
#
# It never reads your manifests. Any set of manifests that behaves this way passes.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube

NS=m11-l04
EDGE=m11-l04-edge
for ns in $NS $EDGE; do
    kc get namespace "$ns" >/dev/null 2>&1 || fail "namespace $ns does not exist. Run ./setup.sh first."
done
kc -n $EDGE get deploy edge outside >/dev/null 2>&1 || fail "the edge workloads in $EDGE are missing. Run ./teardown.sh && ./setup.sh."
lvl=$(kc get namespace $NS -o jsonpath='{.metadata.labels.pod-security\.kubernetes\.io/enforce}')
[ "$lvl" = restricted ] || fail "namespace $NS no longer enforces Pod Security 'restricted' (enforce=$lvl). Harden the workloads, not the namespace."

FAILS=()
cleanup() {
    kc -n $NS delete pod m11-probe --ignore-not-found --wait=false >/dev/null 2>&1
    kc -n $EDGE delete pod m11-intruder --ignore-not-found --wait=false >/dev/null 2>&1
}
trap cleanup EXIT

# ---- every Deployment has a ready pod ---------------------------------------------------
all_ready() { for d in frontend api worker syncer; do check_k8s_ready $NS $d 1 || return 1; done; }
if ! wait_for 60 all_ready; then
    for d in frontend api worker syncer; do
        check_k8s_ready $NS $d 1 && continue
        why=$(kc -n $NS get events --field-selector reason=FailedCreate -o jsonpath='{range .items[*]}{.involvedObject.name}{"\t"}{.message}{"\n"}{end}' 2>/dev/null \
              | grep "^$d-" | tail -1 | cut -f2 | cut -c1-200)
        [ -n "$why" ] || why=$(kc -n $NS get pods -l app=$d -o jsonpath='{range .items[*]}{.status.containerStatuses[*].state.waiting.reason}{" "}{end}' 2>/dev/null)
        FAILS+=("deployment $d has no ready pod. ${why:+Latest reason: $why}")
    done
    printf '  - %s\n' "${FAILS[@]}" >&2
    fail "not every workload is running under 'restricted' (above)."
fi
wait_for 30 kc -n $EDGE rollout status deploy/edge --timeout=5s || fail "the edge pod in $EDGE is not ready."
wait_for 30 kc -n $EDGE rollout status deploy/outside --timeout=5s || fail "the outside pod in $EDGE is not ready."

# A running pod of the current rollout (not one that is still terminating).
pod_of() {
    kc -n $NS get pods -l app="$1" --field-selector=status.phase=Running \
        -o go-template='{{range .items}}{{if not .metadata.deletionTimestamp}}{{.metadata.name}}{{"\n"}}{{end}}{{end}}' 2>/dev/null | head -1
}
for d in frontend api worker syncer; do kc -n $NS rollout status deploy/$d --timeout=60s >/dev/null 2>&1; done
ex() { local p=$1; shift; kc -n $NS exec "$p" -- "$@" >/dev/null 2>&1; }

# ---- inside each pod ----------------------------------------------------------------------
for d in frontend api worker syncer; do
    p=$(pod_of $d)
    [ -n "$p" ] || { FAILS+=("no running pod for $d"); continue; }
    ex "$p" sh -c 'touch /m11-probe' && FAILS+=("$d can write to its root filesystem (/). Make it read-only, with writable volumes only where the app writes.")
    uid=$(kc -n $NS exec "$p" -- id -u 2>/dev/null)
    [ "$uid" != 0 ] || FAILS+=("$d runs as UID 0.")
    if [ $d != syncer ]; then
        ex "$p" test -e /var/run/secrets/kubernetes.io/serviceaccount/token \
            && FAILS+=("$d has a ServiceAccount token mounted but never calls the Kubernetes API.")
    fi
done

# ---- the app still works --------------------------------------------------------------------
out=$(kc -n $EDGE exec deploy/edge -- curl -s -m 5 http://frontend.$NS/ 2>/dev/null)
grep -q m11-frontend-ok <<<"$out" || FAILS+=("the edge (app=edge in $EDGE) can't load the frontend page at http://frontend.$NS/.")

wp=$(pod_of worker)
if [ -n "$wp" ]; then
    kc -n $NS exec "$wp" -- rm -f /var/lib/worker/last >/dev/null 2>&1
    wait_for 25 ex "$wp" grep -q m11-api-ok /var/lib/worker/last \
        || FAILS+=("the worker is not getting answers from the api (nothing new in /var/lib/worker/last after 25s).")
    hb=$(kc -n $NS exec "$wp" -- cat /var/lib/worker/heartbeat 2>/dev/null)
    [ -n "$hb" ] && [ $(( $(date +%s) - hb )) -lt 30 ] || FAILS+=("the worker's heartbeat (/var/lib/worker/heartbeat) is stale or missing.")
fi
ap=$(pod_of api)
[ -n "$ap" ] && { wait_for 15 ex "$ap" test -s /var/log/api/access.log \
    || FAILS+=("the api is not writing its access log to /var/log/api/access.log."); }

sp=$(pod_of syncer)
if [ -n "$sp" ]; then
    nonce="n$(date +%s)$RANDOM"
    kc -n $NS patch configmap feature-flags --type merge -p "{\"data\":{\"nonce\":\"$nonce\"}}" >/dev/null
    wait_for 40 ex "$sp" grep -q "$nonce" /tmp/flags.json \
        || FAILS+=("the syncer did not pick up a change to the feature-flags ConfigMap within 40s (it reads it from the Kubernetes API into /tmp/flags.json).")
fi

# ---- flows that must be blocked ---------------------------------------------------------------
# Positive control first: the edge namespace has no policies, so edge -> outside must work.
kc -n $EDGE exec deploy/edge -- curl -s -m 5 http://outside.$EDGE:8080/ 2>/dev/null | grep -q m11-outside \
    || unrunnable "the edge can't reach its own 'outside' service; the edge namespace itself is broken. Run ./teardown.sh && ./setup.sh."

blocked_curl_edge() { # <desc> <url>
    kc -n $EDGE exec deploy/edge -- curl -s -m 4 -o /dev/null "$2" >/dev/null 2>&1 && FAILS+=("$1 is allowed; it must be blocked.")
}
blocked_wget() { # <desc> <pod> <url>
    [ -n "$2" ] || return 0
    kc -n $NS exec "$2" -- wget -q -T 4 -O /dev/null "$3" >/dev/null 2>&1 && FAILS+=("$1 is allowed; it must be blocked.")
}
blocked_curl_edge "edge -> api:8080" "http://api.$NS:8080/status.json"
blocked_wget "frontend -> api:8080" "$(pod_of frontend)" "http://api:8080/status.json"
blocked_wget "worker -> outside ($EDGE)" "$wp" "http://outside.$EDGE:8080/"
blocked_wget "api -> frontend" "$ap" "http://frontend/"
[ -n "$sp" ] && kc -n $NS exec "$sp" -- curl -s -m 4 -o /dev/null http://api:8080/status.json >/dev/null 2>&1 \
    && FAILS+=("syncer -> api:8080 is allowed; it must be blocked.")

# Fresh test pods (a previous run's may still be terminating).
kc -n $EDGE delete pod m11-intruder --ignore-not-found --wait=true >/dev/null 2>&1
kc -n $NS delete pod m11-probe --ignore-not-found --wait=true >/dev/null 2>&1
# A pod in the edge namespace that is not the edge.
cat <<EOF | kc apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: m11-intruder
  namespace: $EDGE
  labels: {app: intruder}
spec:
  terminationGracePeriodSeconds: 1
  containers:
  - name: c
    image: curlimages/curl:8.11.1
    command: ["sh", "-c", "sleep 600"]
EOF
# A new pod in the namespace with no role: DNS yes, everything else no.
cat <<EOF | kc apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: m11-probe
  namespace: $NS
  labels: {app: m11-probe}
spec:
  terminationGracePeriodSeconds: 1
  automountServiceAccountToken: false
  securityContext:
    runAsNonRoot: true
    runAsUser: 65534
    seccompProfile: {type: RuntimeDefault}
  containers:
  - name: c
    image: busybox:1.36.1
    command: ["sh", "-c", "sleep 600"]
    securityContext:
      allowPrivilegeEscalation: false
      readOnlyRootFilesystem: true
      capabilities: {drop: ["ALL"]}
EOF
kc -n $EDGE wait --for=condition=Ready pod/m11-intruder --timeout=60s >/dev/null 2>&1 || unrunnable "verify's test pod in $EDGE did not start."
kc -n $NS wait --for=condition=Ready pod/m11-probe --timeout=60s >/dev/null 2>&1 || unrunnable "verify's test pod in $NS did not start."
kc -n $EDGE exec m11-intruder -- curl -s -m 4 -o /dev/null http://frontend.$NS/ >/dev/null 2>&1 \
    && FAILS+=("a pod in $EDGE that is not the edge (app=intruder) can reach the frontend; only app=edge may.")
wait_for 10 ex m11-probe nslookup api.$NS.svc.cluster.local \
    || FAILS+=("a new pod in $NS can't resolve DNS; every pod must be able to.")
blocked_wget "a new, unlabelled pod in $NS -> api" m11-probe "http://api:8080/status.json"
blocked_wget "a new, unlabelled pod in $NS -> frontend" m11-probe "http://frontend/"
blocked_wget "a new, unlabelled pod in $NS -> outside ($EDGE)" m11-probe "http://outside.$EDGE:8080/"

if [ ${#FAILS[@]} -gt 0 ]; then
    printf '  - %s\n' "${FAILS[@]}" >&2
    fail "${#FAILS[@]} check(s) failed (above)."
fi
pass "all four workloads run under 'restricted' with read-only roots, no stray tokens, and only the contracted flows"
