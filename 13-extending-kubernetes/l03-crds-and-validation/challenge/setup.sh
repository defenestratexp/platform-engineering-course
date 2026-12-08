#!/usr/bin/env bash
# l03 setup: copies the starter CRD to work/crd.yaml (git-ignored). Everything in this
# challenge is cluster-scoped (a CRD and TenantNamespace objects named m13-l03-*), so
# there is no namespace. Your work/ is never overwritten.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
if [ -e "$DRILL_DIR/work/crd.yaml" ]; then
    echo "work/crd.yaml already exists; leaving it alone. Delete it to start over."
else
    mkdir -p "$DRILL_DIR/work"
    cp "$DRILL_DIR/starter/crd.yaml" "$DRILL_DIR/work/crd.yaml"
    echo "Starter CRD copied to work/crd.yaml."
fi
echo
echo "Install it with: kubectl --context $DRILL_KUBE_CONTEXT apply --server-side -f work/crd.yaml"
