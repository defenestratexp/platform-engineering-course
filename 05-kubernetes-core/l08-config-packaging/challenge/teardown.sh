#!/usr/bin/env bash
# l08 teardown: uninstalls the release and removes the namespace.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m05-l08
if command -v helm >/dev/null 2>&1; then
    helm --kube-context "$DRILL_KUBE_CONTEXT" -n "$NS" uninstall greeter --wait 2>/dev/null || true
fi
kc delete namespace "$NS" --ignore-not-found --wait=true
echo "release greeter and namespace $NS removed."
