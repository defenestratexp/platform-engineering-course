#!/usr/bin/env bash
# Builds the broken environment for b1-k8s-no-endpoints. Idempotent: resets to the broken state.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace drill-b1 --ignore-not-found --wait=true >/dev/null
kc apply -f "$DRILL_DIR/manifests/" >/dev/null
wait_for 120 check_k8s_ready drill-b1 orders-api 2 || true
wait_for 60 check_k8s_ready drill-b1 checkout 1 || true
sleep 8
echo
echo "Environment up in namespace drill-b1. The report is in README.md."
echo "Recent checkout output:"
kc -n drill-b1 logs deploy/checkout --tail 3 2>/dev/null | sed 's/^/    /'
