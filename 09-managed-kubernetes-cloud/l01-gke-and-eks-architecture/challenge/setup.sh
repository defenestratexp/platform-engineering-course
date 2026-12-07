#!/usr/bin/env bash
# l01 setup: copies the plan template and the web manifests into work/, then
# deploys web (as it runs today) and the load loop into namespace m09-l01.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
require_kube
NS=m09-l01
WORK="$DRILL_DIR/work"
if [ -e "$WORK" ]; then
    echo "work/ already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
[ "$(kc get nodes --no-headers 2>/dev/null | wc -l)" -ge 2 ] \
    || unrunnable "the drill needs at least two nodes (k3d cluster create practice --agents 1)."
if [ "$(kc get namespace "$NS" -o jsonpath='{.status.phase}' 2>/dev/null)" = "Terminating" ]; then
    echo "Waiting for the previous $NS namespace to finish deleting..."
    kc wait --for=delete "namespace/$NS" --timeout=180s >/dev/null 2>&1 \
        || unrunnable "namespace $NS is stuck terminating; check: kubectl get ns $NS -o yaml"
fi
kc get namespace "$NS" >/dev/null 2>&1 && { echo "namespace $NS already exists; run ./teardown.sh first." >&2; exit 1; }
mkdir -p "$WORK"
cp -R "$DRILL_DIR/starter/." "$WORK/"
kc create namespace "$NS" >/dev/null
kc label namespace "$NS" course=platform-engineering >/dev/null
kc -n "$NS" apply -f "$WORK/manifests/web.yaml" >/dev/null
kc -n "$NS" apply -f "$DRILL_DIR/manifests/load.yaml" >/dev/null
assert_k8s_ready "$NS" web 1
kc -n "$NS" wait --for=condition=Ready pod/load --timeout=120s >/dev/null
echo "Ready. Plan: work/upgrade-plan.json. Workload: work/manifests/web.yaml in namespace $NS."
echo "Watch the load loop with: kubectl -n $NS logs -f load"
