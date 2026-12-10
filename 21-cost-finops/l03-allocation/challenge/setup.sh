#!/usr/bin/env bash
# l03 setup: deploys the shop's workloads into namespaces m21-l03-shop, m21-l03-search and
# m21-l03-shared, exactly as the teams left them, and copies starter/allocation.json to
# work/ (git-ignored). Your work/ is never overwritten.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
for ns in m21-l03-shop m21-l03-search m21-l03-shared; do
    if kc get namespace "$ns" >/dev/null 2>&1; then
        echo "namespace $ns already exists; run ./teardown.sh first for a clean start." >&2
        exit 1
    fi
done
kc apply -f "$DRILL_DIR/manifests/workloads.yaml" >/dev/null
for d in m21-l03-shop/checkout-api m21-l03-shop/catalog-api m21-l03-shop/catalog-indexer \
         m21-l03-search/search-api m21-l03-shared/edge-proxy; do
    kc -n "${d%/*}" rollout status "deploy/${d#*/}" --timeout=120s >/dev/null
done
mkdir -p "$DRILL_DIR/work"
[ -f "$DRILL_DIR/work/allocation.json" ] || cp "$DRILL_DIR/starter/allocation.json" "$DRILL_DIR/work/allocation.json"
cat <<MSG
The shop is running in m21-l03-shop, m21-l03-search and m21-l03-shared.

  kubectl --context k3d-practice get deploy,pods -A -l app.kubernetes.io/name --show-labels

Fix the workloads so their cost can be allocated, then write work/allocation.json.
MSG
