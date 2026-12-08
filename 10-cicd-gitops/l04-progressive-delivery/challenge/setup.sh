#!/usr/bin/env bash
# l04 setup: makes sure the shared course-argo cluster is up, installs Argo
# Rollouts (pinned), builds the checkout images 1.0.0-1.3.0 locally and imports
# them into the cluster, creates the git repository m10-l04 from starter/, clones
# it to work/, and applies the Argo CD Application for checkout.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
DRILL_KUBE_CONTEXT=k3d-course-argo
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-argo/common.sh"
. "$DRILL_DIR/_l04_lib.sh"
WORK="$DRILL_DIR/work"
if [ -e "$WORK" ]; then
    echo "work/ already exists; run ./teardown.sh --keep-cluster first for a clean start." >&2
    exit 1
fi
argo_up
argo_install_rollouts
if [ "$(kc get namespace "$L04_NS" -o jsonpath='{.status.phase}' 2>/dev/null)" = "Terminating" ]; then
    kc wait --for=delete "namespace/$L04_NS" --timeout=180s >/dev/null 2>&1 || unrunnable "namespace $L04_NS is stuck terminating."
fi
kc -n argocd get application "$L04_APP" >/dev/null 2>&1 && { echo "$L04_APP already exists; run ./teardown.sh --keep-cluster first." >&2; exit 1; }
echo "Building the checkout images..."
l04_build_images
argo_repo_init m10-l04 "$DRILL_DIR/starter" "$WORK"
kc apply -f "$WORK/argocd/application.yaml" >/dev/null 2>&1 || unrunnable "could not apply argocd/application.yaml."
wait_for 180 argo_app_synced_healthy "$L04_APP" || unrunnable "$L04_APP did not become Synced and Healthy (kubectl -n argocd get application $L04_APP -o yaml)."
echo
echo "Ready. checkout 1.0.0 runs as a Deployment in namespace $L04_NS, managed by Argo CD ($L04_APP)."
echo "Your clone of the config repository is work/."
