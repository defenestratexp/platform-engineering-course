#!/usr/bin/env bash
# l01 teardown: removes release ledger and namespace m23-l01. Leaves chart/ and deploy/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m23-l01
if command -v helm >/dev/null 2>&1; then
    helm --kube-context "$DRILL_KUBE_CONTEXT" -n "$NS" uninstall ledger --wait >/dev/null 2>&1 || true
fi
kc delete namespace "$NS" --ignore-not-found --wait=true
echo "release ledger and namespace $NS removed."
