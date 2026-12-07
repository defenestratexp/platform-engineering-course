#!/usr/bin/env bash
# Builds the broken environment for e9-k8s-oomkilled-evidence. Idempotent: resets to the
# broken state. Namespace drill-e9 on the k3d practice cluster; nothing else is touched.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=drill-e9
kc delete namespace $NS --ignore-not-found --wait=true >/dev/null
rm -rf "$DRILL_DIR/.state"; mkdir -p "$DRILL_DIR/.state"
kc apply -f "$DRILL_DIR/manifests/00-namespace.yaml" >/dev/null
kc apply -f "$DRILL_DIR/manifests/" >/dev/null
killed() {
    kc -n $NS get pods -l app.kubernetes.io/name=invoice-rollup \
        -o jsonpath='{.items[0].status.containerStatuses[0].lastState.terminated.reason}' 2>/dev/null | grep -q .
}
wait_for 240 killed || unrunnable "the job's pod never got going - check the cluster."
kc -n $NS get pods -l app.kubernetes.io/name=invoice-rollup -o jsonpath='{.items[0].metadata.uid}' > "$DRILL_DIR/.state/pod-uid"
echo
echo "Environment up in namespace $NS. The report is in README.md."
kc -n $NS get job,pods 2>/dev/null | sed 's/^/    /'
