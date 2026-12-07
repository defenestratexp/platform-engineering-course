#!/usr/bin/env bash
# m06-l08 setup: builds the shop namespace in the state the ticket describes.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m06-l08

if kc get namespace "$NS" >/dev/null 2>&1; then
    echo "namespace $NS already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
kc create namespace "$NS" >/dev/null
kc -n "$NS" create configmap shop-app --from-file=app.py="$DRILL_DIR/manifests/app.py" >/dev/null
kc apply -f "$DRILL_DIR/manifests/shop.yaml" >/dev/null
for d in catalog ledger storefront; do kc -n "$NS" rollout status deploy/$d --timeout=120s >/dev/null; done
sleep 8
echo "Namespace $NS is up. Read README.md for the ticket."
echo "Recent storefront log:"
kc -n "$NS" logs deploy/storefront --tail 2 2>/dev/null | sed 's/^/    /'
