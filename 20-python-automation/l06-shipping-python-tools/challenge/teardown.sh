#!/usr/bin/env bash
# Deletes the namespace m20-l06 and any cluster-scoped RBAC named m20-l06-*, and removes the
# podreaper:dev image from Docker and from the k3d nodes. Leaves work/ and .venv/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
if command -v kubectl >/dev/null && kc get --raw /readyz >/dev/null 2>&1; then
    kc delete namespace m20-l06 --ignore-not-found --wait=true --timeout=120s
    for kind in clusterrolebinding clusterrole; do
        kc get "$kind" -o name 2>/dev/null | grep '/m20-l06-' | xargs -r kubectl --context "$DRILL_KUBE_CONTEXT" delete
    done
else
    echo "cluster $DRILL_KUBE_CONTEXT not reachable; namespace m20-l06 not deleted" >&2
fi
if command -v docker >/dev/null; then
    cluster=${DRILL_KUBE_CONTEXT#k3d-}
    for node in $(docker ps --format '{{.Names}}' | grep "^k3d-$cluster-\(server\|agent\)-"); do
        docker exec "$node" crictl rmi docker.io/library/podreaper:dev >/dev/null 2>&1 || true
    done
    docker image rm podreaper:dev >/dev/null 2>&1 && echo "removed image podreaper:dev"
fi
exit 0
