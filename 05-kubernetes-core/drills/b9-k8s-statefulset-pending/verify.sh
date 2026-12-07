#!/usr/bin/env bash
# Objective pass/fail for b9-k8s-statefulset-pending. No self-grading.
#
# Asserts the SYMPTOM is gone: ledger-db-0 is Ready on a Bound PersistentVolumeClaim,
# AND its data survives the pod being deleted. verify writes a token into the data
# directory, deletes the pod, waits for the StatefulSet to bring it back, and reads
# the token. Swapping the volume for an emptyDir gets the pod Running but loses the
# data on restart, so it fails. Any fix that gives it real persistent storage passes.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"

require_kube
NS=drill-b9
DATA=/var/lib/ledger
kc -n $NS get statefulset ledger-db >/dev/null 2>&1 || fail "the ledger-db StatefulSet does not exist. It is the thing being fixed; re-create it."

ready() { [ "$(kc -n $NS get pod ledger-db-0 -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)" = True ]; }
wait_for 90 ready || fail "ledger-db-0 is not Ready: $(kc -n $NS get pod ledger-db-0 --no-headers 2>&1 | awk '{print $3}')"

claim=$(kc -n $NS get pod ledger-db-0 -o jsonpath='{.spec.volumes[?(@.persistentVolumeClaim)].persistentVolumeClaim.claimName}')
[ -n "$claim" ] || fail "ledger-db-0 is Running, but not on a PersistentVolumeClaim. Its data will not survive a restart."
[ "$(kc -n $NS get pvc "$claim" -o jsonpath='{.status.phase}' 2>/dev/null)" = Bound ] || fail "PVC $claim is not Bound."

token="verify-$$-$RANDOM"
kc -n $NS exec ledger-db-0 -- sh -c "echo $token > $DATA/.verify-token" >/dev/null 2>&1 \
    || fail "could not write to $DATA in ledger-db-0."
info "wrote a token to $DATA; deleting ledger-db-0 to check it persists..."
kc -n $NS delete pod ledger-db-0 --wait=true >/dev/null 2>&1
sleep 3
wait_for 120 ready || fail "ledger-db-0 did not come back Ready after a restart."
got=$(kc -n $NS exec ledger-db-0 -- cat $DATA/.verify-token 2>/dev/null)
kc -n $NS exec ledger-db-0 -- rm -f $DATA/.verify-token >/dev/null 2>&1
[ "$got" = "$token" ] || fail "the data did not survive a pod restart. ledger-db needs persistent storage, not just a Running pod."
pass "ledger-db-0 is Ready on Bound PVC $claim, and its data survives a restart."
