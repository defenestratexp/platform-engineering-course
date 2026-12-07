#!/usr/bin/env bash
# l06 verify: every replica of StatefulSet notes is Ready, keeps /data on its own
# persistent claim, and finds its data again after its pod is deleted and recreated.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd jq
NS=m05-l06
STS=notes

kc get namespace "$NS" >/dev/null 2>&1 || unrunnable "namespace $NS does not exist. Run ./setup.sh first."
kc -n "$NS" get statefulset "$STS" >/dev/null 2>&1 || fail "StatefulSet $STS does not exist in $NS."

replicas=$(kc -n "$NS" get sts "$STS" -o jsonpath='{.spec.replicas}')
[ "${replicas:-0}" -ge 2 ] || fail "StatefulSet $STS must run at least 2 replicas (spec.replicas is ${replicas:-unset})."

all_ready() {
    local r
    r=$(kc -n "$NS" get sts "$STS" -o jsonpath='{.status.readyReplicas}')
    [ "${r:-0}" -ge "$replicas" ] || return 1
    local i
    for i in $(seq 0 $((replicas - 1))); do
        [ "$(kc -n "$NS" get pod "$STS-$i" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)" = True ] || return 1
    done
}
wait_for 90 all_ready || fail "StatefulSet $STS does not have all $replicas replicas Ready. Start with: kubectl -n $NS get pods,pvc"

# /data in each pod must be backed by a PersistentVolumeClaim that is Bound.
claim_for_data() {
    kc -n "$NS" get pod "$1" -o json | jq -r '
        .spec as $s
        | [ $s.containers[] | select(.name == "notes") | .volumeMounts[]? | select(.mountPath == "/data") | .name ][0] as $v
        | if $v == null then "NOMOUNT"
          else ([ $s.volumes[] | select(.name == $v) | .persistentVolumeClaim.claimName ][0] // "NOTPVC")
          end'
}
declare -A claim marker uid
for i in $(seq 0 $((replicas - 1))); do
    pod="$STS-$i"
    marker[$i]="note-$RANDOM$RANDOM-$i"
    uid[$i]=$(kc -n "$NS" get pod "$pod" -o jsonpath='{.metadata.uid}')
    kc -n "$NS" exec "$pod" -c notes -- sh -c "mkdir -p /data && echo '${marker[$i]}' > /data/verify-marker" \
        || fail "could not write to /data in $pod."
done
info "wrote a marker to /data in each of $replicas replicas"

# Restart every replica and read the markers back.
kc -n "$NS" delete pod $(for i in $(seq 0 $((replicas - 1))); do echo "$STS-$i"; done) --wait=true >/dev/null \
    || unrunnable "could not delete the pods."
recreated() {
    local i
    for i in $(seq 0 $((replicas - 1))); do
        local u; u=$(kc -n "$NS" get pod "$STS-$i" -o jsonpath='{.metadata.uid}' 2>/dev/null)
        [ -n "$u" ] && [ "$u" != "${uid[$i]}" ] || return 1
    done
    all_ready
}
wait_for 180 recreated || fail "after deleting the pods, StatefulSet $STS did not come back with all $replicas replicas Ready within 3 minutes."

for i in $(seq 0 $((replicas - 1))); do
    got=$(kc -n "$NS" exec "$STS-$i" -c notes -- cat /data/verify-marker 2>/dev/null)
    [ "$got" = "${marker[$i]}" ] || fail "$STS-$i lost its data: /data/verify-marker is '${got:-missing}' after the pod was recreated."
done

for i in $(seq 0 $((replicas - 1))); do
    pod="$STS-$i"
    c=$(claim_for_data "$pod")
    case "$c" in
        NOMOUNT) fail "the data survived, but nothing is mounted at /data in $pod; it can't be relied on." ;;
        NOTPVC)  fail "the data survived, but /data in $pod is not a PersistentVolumeClaim; it won't follow the pod." ;;
    esac
    phase=$(kc -n "$NS" get pvc "$c" -o jsonpath='{.status.phase}' 2>/dev/null)
    [ "$phase" = Bound ] || fail "claim $c used by $pod is ${phase:-missing}, not Bound."
    claim[$i]=$c
    [ "$i" -eq 0 ] || [ "$c" != "${claim[0]}" ] || fail "$STS-0 and $pod share claim $c; each replica needs its own."
done

pass "all $replicas replicas Ready, each on its own claim, and data survived a restart"
