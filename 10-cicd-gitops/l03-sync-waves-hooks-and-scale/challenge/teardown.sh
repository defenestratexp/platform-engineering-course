#!/usr/bin/env bash
# l03 teardown: deletes the root Application and everything under it, the
# namespaces and CRD it created, the git repository and work/. Then deletes the
# whole course-argo cluster, unless you pass --keep-cluster (l04 reuses it).
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
DRILL_KUBE_CONTEXT=k3d-course-argo
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-argo/common.sh"
. "$DRILL_DIR/_l03_lib.sh"
argo_reachable && l03_wipe
argo_repo_remove m10-l03
rm -rf "$DRILL_DIR/work"
echo "l03 resources, repository and work/ removed."
if [ "${1:-}" != "--keep-cluster" ]; then argo_down; fi
