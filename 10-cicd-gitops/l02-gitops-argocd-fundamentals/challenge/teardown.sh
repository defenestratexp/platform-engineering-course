#!/usr/bin/env bash
# l02 teardown: deletes the Applications (and what they deployed), the AppProject,
# the namespaces, the git repository and work/. Then deletes the whole course-argo
# cluster, unless you pass --keep-cluster (l03 and l04 reuse it).
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
DRILL_KUBE_CONTEXT=k3d-course-argo
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-argo/common.sh"
if argo_reachable; then
    kc -n argocd delete application m10-l02-web m10-l02-api m10-l02-worker m10-l02-reports \
        --ignore-not-found --timeout=120s >/dev/null 2>&1 || true
    kc -n argocd delete appproject m10-l02 --ignore-not-found >/dev/null 2>&1 || true
    kc delete namespace m10-l02-web m10-l02-api m10-l02-worker m10-l02-reports --ignore-not-found --wait=false >/dev/null 2>&1 || true
fi
argo_repo_remove m10-l02
rm -rf "$DRILL_DIR/work"
echo "l02 resources, repository and work/ removed."
if [ "${1:-}" != "--keep-cluster" ]; then argo_down; fi
