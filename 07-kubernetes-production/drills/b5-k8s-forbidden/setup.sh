#!/usr/bin/env bash
# Builds the broken environment for b5-k8s-forbidden. Idempotent: resets to the broken state.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace drill-b5 --ignore-not-found --wait=true >/dev/null
kc apply -f "$DRILL_DIR/manifests/" >/dev/null
wait_for 120 check_k8s_ready drill-b5 release-bot 1 || true
wait_for 60 check_k8s_ready drill-b5 storefront 1 || true
sleep 8
echo
echo "Environment up in namespace drill-b5. The report is in README.md."
echo "Recent release-bot output:"
kc -n drill-b5 logs deploy/release-bot --tail 2 2>/dev/null | sed 's/^/    /'
