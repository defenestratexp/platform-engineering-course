#!/usr/bin/env bash
# l01 setup: an empty namespace for the build-to-contract task.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube

NS=m05-l01
if kc get namespace "$NS" >/dev/null 2>&1; then
    echo "namespace $NS already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
kc create namespace "$NS"
mkdir -p "$DRILL_DIR/work"
echo
echo "Namespace $NS is ready. Read README.md for the contract; put your manifests in work/."
