#!/usr/bin/env bash
# l03 setup: the checkout Deployment and Service in namespace m05-l03.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube

NS=m05-l03
if kc get namespace "$NS" >/dev/null 2>&1; then
    echo "namespace $NS already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
kc create namespace "$NS"
kc -n "$NS" apply -f "$DRILL_DIR/manifests/checkout.yaml"
echo
echo "Starting state is up. Watch it for a minute (kubectl -n $NS get pods -w), then read README.md."
