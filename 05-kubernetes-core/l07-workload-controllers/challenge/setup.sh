#!/usr/bin/env bash
# l07 setup: namespace m05-l07 and the shard worker kit. Your manifests go in work/.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m05-l07

if kc get namespace "$NS" >/dev/null 2>&1; then
    echo "namespace $NS already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
kc create namespace "$NS"
kc -n "$NS" create configmap shard-kit --save-config --from-file=run.sh="$DRILL_DIR/kit/run.sh"
mkdir -p "$DRILL_DIR/work"
echo
echo "Namespace $NS is ready. Write your manifests in work/ (see README.md)."
