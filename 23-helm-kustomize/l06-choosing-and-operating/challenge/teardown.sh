#!/usr/bin/env bash
# l06 teardown: uninstalls orders, deletes namespace m23-l06, and deletes the BackupPolicy
# CRD (Helm never deletes CRDs it installed from crds/). Leaves chart/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m23-l06
if command -v helm >/dev/null 2>&1; then
    helm --kube-context "$DRILL_KUBE_CONTEXT" -n "$NS" uninstall orders --wait >/dev/null 2>&1 || true
fi
kc delete namespace "$NS" --ignore-not-found --wait=true
kc delete crd backuppolicies.ops.m23-l06.example.com --ignore-not-found
rm -rf "$DRILL_DIR/.state"
echo "release orders, namespace $NS and the BackupPolicy CRD removed."
