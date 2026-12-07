#!/usr/bin/env bash
# l05 setup: namespace m05-l05 with the shared counter ConfigMap.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m05-l05

if kc get namespace "$NS" >/dev/null 2>&1; then
    echo "namespace $NS already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
kc create namespace "$NS"
kc -n "$NS" create configmap counter --from-literal=count=0
if [ ! -e "$DRILL_DIR/work/bump.sh" ]; then
    mkdir -p "$DRILL_DIR/work" && cp "$DRILL_DIR/starter/bump.sh" "$DRILL_DIR/work/bump.sh"
    echo "Copied the starter bump.sh into work/."
fi
echo
echo "Namespace $NS is ready with ConfigMap counter (count=0). Read README.md for the contract."
