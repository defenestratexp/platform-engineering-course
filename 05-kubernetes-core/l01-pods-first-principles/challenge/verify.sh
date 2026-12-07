#!/usr/bin/env bash
# l01 verify: the report Pod runs seed -> shipper (ready) -> app, the shipper is a
# long-running init-phase container, the app never restarted, the shared volumes work,
# and it all holds again on a freshly created Pod.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd jq
NS=m05-l01

kc get namespace "$NS" >/dev/null 2>&1 || fail "namespace $NS does not exist. Run ./setup.sh first."
kc -n "$NS" get deploy report >/dev/null 2>&1 || fail "deployment report does not exist in $NS."
kc -n "$NS" get svc report >/dev/null 2>&1 || fail "service report does not exist in $NS."

# The single live (not terminating) report Pod, as JSON.
live_pod_json() {
    kc -n "$NS" get pods -l app=report -o json 2>/dev/null \
        | jq -c '[.items[] | select(.metadata.deletionTimestamp == null)]'
}

check_one_pod() {
    local pods
    pods=$(live_pod_json) || return 1
    [ "$(echo "$pods" | jq 'length')" -eq 1 ] || return 1
    [ "$(echo "$pods" | jq -r '.[0].status.conditions[]? | select(.type=="Ready") | .status')" = "True" ]
}

check_pod() {
    local label=$1 pods n pod
    wait_for 90 check_one_pod \
        || fail "($label) expected exactly one Ready pod labelled app=report within 90s. Look at: kubectl -n $NS get pods -l app=report"
    pods=$(live_pod_json)
    n=$(echo "$pods" | jq 'length')
    [ "$n" -eq 1 ] || fail "($label) expected 1 live report pod, found $n."
    pod=$(echo "$pods" | jq -c '.[0]')
    POD_NAME=$(echo "$pod" | jq -r '.metadata.name')
    POD_UID=$(echo "$pod" | jq -r '.metadata.uid')

    # Where each container is listed, and its state.
    local seed shipper app
    seed=$(echo "$pod" | jq -c '.status.initContainerStatuses[]? | select(.name=="seed")')
    shipper=$(echo "$pod" | jq -c '.status.initContainerStatuses[]? | select(.name=="shipper")')
    app=$(echo "$pod" | jq -c '.status.containerStatuses[]? | select(.name=="app")')
    [ -n "$seed" ] || fail "($label) no init-phase container named seed in pod $POD_NAME."
    [ -n "$app" ] || fail "($label) no regular container named app in pod $POD_NAME."
    if echo "$pod" | jq -e '.status.containerStatuses[]? | select(.name=="shipper")' >/dev/null; then
        fail "($label) shipper is listed among the regular containers. It must run as a helper in the init phase and keep running."
    fi
    [ -n "$shipper" ] || fail "($label) no init-phase container named shipper in pod $POD_NAME."

    # seed finished cleanly; shipper is still running; app running.
    [ "$(echo "$seed" | jq -r '.state.terminated.exitCode // "none"')" = "0" ] \
        || fail "($label) seed has not terminated with exit code 0."
    echo "$shipper" | jq -e '.state.running' >/dev/null \
        || fail "($label) shipper is not running in a Running pod. A helper that keeps running in the init phase is a specific kind of init container."
    echo "$app" | jq -e '.state.running' >/dev/null || fail "($label) app is not running."

    # Order, from the kubelet's own timestamps (second resolution).
    local seed_end ship_start app_start
    seed_end=$(echo "$seed" | jq '.state.terminated.finishedAt | fromdateiso8601')
    ship_start=$(echo "$shipper" | jq '.state.running.startedAt | fromdateiso8601')
    app_start=$(echo "$app" | jq '.state.running.startedAt | fromdateiso8601')
    info "($label) seed finished $seed_end, shipper started $ship_start, app started $app_start"
    [ "$ship_start" -ge "$seed_end" ] || fail "($label) shipper started before seed finished."
    [ "$app_start" -ge $(( ship_start + 4 )) ] \
        || fail "($label) app started $(( app_start - ship_start ))s after shipper; the shipper needs ~5s to become ready, so app started before it was ready."

    # No restarts anywhere (a failed start of app shows here even if it later recovered).
    local restarts
    restarts=$(echo "$pod" | jq '[.status.initContainerStatuses[]?, .status.containerStatuses[]? | .restartCount] | add')
    [ "$restarts" -eq 0 ] || fail "($label) containers in $POD_NAME have restarted $restarts time(s). Look at: kubectl -n $NS describe pod $POD_NAME"

    # Behaviour: the Service serves seed's file, and the shipper ships app's log lines.
    body() { kc get --raw "/api/v1/namespaces/$NS/services/report:80/proxy/" 2>/dev/null; }
    check_body() { body | grep -qx 'schema=v3'; }
    wait_for 30 check_body || fail "($label) a request through service report:80 did not return 'schema=v3'."
    check_ship() { kc -n "$NS" logs "$POD_NAME" -c shipper 2>/dev/null | grep -q 'report heartbeat'; }
    wait_for 20 check_ship || fail "($label) shipper's output has no 'report heartbeat' lines: it isn't reading the file app writes."
}

replicas=$(kc -n "$NS" get deploy report -o jsonpath='{.spec.replicas}')
[ "${replicas:-0}" -eq 1 ] || fail "deployment report must run exactly 1 replica (spec.replicas is ${replicas:-unset})."
kc -n "$NS" rollout status deploy/report --timeout=90s >/dev/null 2>&1 \
    || fail "deployment report is not fully rolled out. Look at: kubectl -n $NS rollout status deploy/report"

check_pod "current pod"
first_uid=$POD_UID

info "deleting $POD_NAME to check a fresh pod starts the same way ..."
kc -n "$NS" delete pod "$POD_NAME" --wait=false >/dev/null 2>&1
new_pod() { [ "$(live_pod_json | jq -r '.[0].metadata.uid // ""')" != "$first_uid" ] && [ -n "$(live_pod_json | jq -r '.[0].metadata.uid // ""')" ]; }
wait_for 30 new_pod || fail "no replacement pod appeared after deleting $POD_NAME."
check_pod "fresh pod"

pass "seed, then a ready shipper, then app, on every start; shared volumes and Service work"
