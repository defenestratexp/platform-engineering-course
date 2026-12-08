#!/usr/bin/env bash
# l04 teardown: deletes the Application (and what it deployed), the namespace,
# the git repository, work/ and the locally built checkout images. Argo Rollouts
# stays installed until the cluster goes. Then deletes the whole course-argo
# cluster, unless you pass --keep-cluster.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
DRILL_KUBE_CONTEXT=k3d-course-argo
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-argo/common.sh"
. "$DRILL_DIR/_l04_lib.sh"
if argo_reachable; then
    kc -n argocd delete application "$L04_APP" --ignore-not-found --timeout=120s >/dev/null 2>&1 || true
    kc delete namespace "$L04_NS" --ignore-not-found --wait=false >/dev/null 2>&1 || true
fi
argo_repo_remove m10-l04
rm -rf "$DRILL_DIR/work"
command -v docker >/dev/null 2>&1 && l04_remove_images
echo "l04 resources, repository, images and work/ removed."
if [ "${1:-}" != "--keep-cluster" ]; then argo_down; fi
