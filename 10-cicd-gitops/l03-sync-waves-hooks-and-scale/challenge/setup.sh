#!/usr/bin/env bash
# l03 setup: makes sure the shared course-argo cluster is up, creates the git
# repository m10-l03 from starter/, clones it to work/, and applies the root
# Application (bootstrap/root.yaml) the way a cluster bootstrap would.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
DRILL_KUBE_CONTEXT=k3d-course-argo
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-argo/common.sh"
WORK="$DRILL_DIR/work"
if [ -e "$WORK" ]; then
    echo "work/ already exists; run ./teardown.sh --keep-cluster first for a clean start." >&2
    exit 1
fi
argo_up
kc -n argocd get application m10-l03-root >/dev/null 2>&1 && { echo "m10-l03-root already exists; run ./teardown.sh --keep-cluster first." >&2; exit 1; }
argo_repo_init m10-l03 "$DRILL_DIR/starter" "$WORK"
kc apply -f "$WORK/bootstrap/root.yaml" >/dev/null 2>&1 || unrunnable "could not apply bootstrap/root.yaml."
echo
echo "Ready. Your clone of the config repository is work/; the root Application is m10-l03-root."
echo "Watch: kubectl --context k3d-course-argo -n argocd get applications,applicationsets -w"
