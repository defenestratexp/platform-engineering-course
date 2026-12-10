#!/usr/bin/env bash
# l04 teardown: removes release ratings and namespace m23-l04. Leaves work/, chart/ and
# .cache/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m23-l04
if command -v helm >/dev/null 2>&1; then
    helm --kube-context "$DRILL_KUBE_CONTEXT" -n "$NS" uninstall ratings --wait >/dev/null 2>&1 || true
fi
kc delete namespace "$NS" --ignore-not-found --wait=true
echo "release ratings and namespace $NS removed."
