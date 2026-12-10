#!/usr/bin/env bash
# l02 teardown: removes every release in m23-l02 and the namespace. Leaves chart/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m23-l02
if command -v helm >/dev/null 2>&1; then
    for r in $(helm --kube-context "$DRILL_KUBE_CONTEXT" -n "$NS" list -aq 2>/dev/null); do
        helm --kube-context "$DRILL_KUBE_CONTEXT" -n "$NS" uninstall "$r" --wait >/dev/null 2>&1 || true
    done
fi
kc delete namespace "$NS" --ignore-not-found --wait=true
echo "releases in $NS and the namespace removed."
