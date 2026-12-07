#!/usr/bin/env bash
# l03 verify: checkout serves through its Service with zero failed requests while a
# rolling restart replaces every pod, and no container restarts along the way.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd jq
NS=m05-l03
LOADGEN=l03-loadgen

kc get namespace "$NS" >/dev/null 2>&1 || fail "namespace $NS does not exist. Run ./setup.sh first."
kc -n "$NS" get deploy checkout >/dev/null 2>&1 || fail "deployment checkout is missing."
kc -n "$NS" get svc checkout >/dev/null 2>&1 || fail "service checkout is missing."

cleanup() { kc -n "$NS" delete pod "$LOADGEN" --ignore-not-found --wait=false >/dev/null 2>&1; }
trap cleanup EXIT

replicas=$(kc -n "$NS" get deploy checkout -o jsonpath='{.spec.replicas}')
[ "${replicas:-0}" -ge 2 ] || fail "checkout must run at least 2 replicas (spec.replicas is ${replicas:-unset})."
kc -n "$NS" rollout status deploy/checkout --timeout=120s >/dev/null 2>&1 \
    || fail "deployment checkout is not fully rolled out before the test. Look at: kubectl -n $NS get pods"

restarts() {
    kc -n "$NS" get pods -l app=checkout -o json \
        | jq -r '[.items[] | select(.metadata.deletionTimestamp == null) | select(any(.status.containerStatuses[]?; .restartCount > 0)) | "\(.metadata.name)(\([.status.containerStatuses[].restartCount] | add))"] | join(" ")'
}
r=$(restarts)
[ -z "$r" ] || fail "checkout containers have restarted: $r. A pod that has to be restarted to come up will do it again on every deploy."

# A client inside the cluster calls the Service ten times a second and logs each result.
kc -n "$NS" delete pod "$LOADGEN" --ignore-not-found --wait=true >/dev/null 2>&1
kc -n "$NS" run "$LOADGEN" --image=busybox:1.36.1 --restart=Never --labels=role=loadgen --command -- \
    sh -c 'while true; do if wget -q -T 2 -O /dev/null http://checkout/; then echo OK; else echo ERR; fi; sleep 0.1; done' >/dev/null \
    || unrunnable "could not start the load generator pod."
kc -n "$NS" wait --for=condition=Ready "pod/$LOADGEN" --timeout=60s >/dev/null 2>&1 \
    || unrunnable "the load generator pod did not start."
count() { kc -n "$NS" logs "$LOADGEN" 2>/dev/null | grep -c "^$1\$"; }
baseline() { [ "$(count OK)" -ge 20 ]; }
wait_for 30 baseline || fail "the Service isn't answering even before the rollout. Look at: kubectl -n $NS get endpointslices"
[ "$(count ERR)" -eq 0 ] || fail "requests through the Service fail even before the rollout ($(count ERR) errors)."

info "rolling every checkout pod while the load runs ..."
kc -n "$NS" rollout restart deploy/checkout >/dev/null || fail "could not trigger a rollout."
kc -n "$NS" rollout status deploy/checkout --timeout=240s >/dev/null 2>&1 \
    || fail "the rollout did not finish in 240s. Look at: kubectl -n $NS get pods; kubectl -n $NS describe pod -l app=checkout"
# Let the old pods finish terminating while the load keeps running.
gone() { [ "$(kc -n "$NS" get pods -l app=checkout -o json | jq '[.items[] | select(.metadata.deletionTimestamp != null)] | length')" -eq 0 ]; }
wait_for 90 gone || fail "old checkout pods are still terminating after 90s."
sleep 5

ok=$(count OK); err=$(count ERR)
info "requests during the test: $ok ok, $err failed"
[ "$err" -eq 0 ] || fail "$err of $(( ok + err )) requests through the Service failed while pods were replaced. Users saw those."
[ "$ok" -ge 100 ] || fail "only $ok successful requests during the test; the load generator wasn't getting through."

r=$(restarts)
[ -z "$r" ] || fail "new checkout pods restarted during the rollout: $r"

pass "zero failed requests across a full rolling restart ($ok requests), and no container restarts"
