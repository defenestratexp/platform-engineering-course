#!/usr/bin/env bash
# Builds the broken environment for b6-k8s-hardening-timeouts. Idempotent: resets to the broken state.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace drill-b6 drill-b6-ledger --ignore-not-found --wait=true >/dev/null
kc apply -f "$DRILL_DIR/manifests/00-namespace.yaml" >/dev/null
kc apply -f "$DRILL_DIR/manifests/" >/dev/null
wait_for 120 check_k8s_ready drill-b6 inventory 2 || true
wait_for 60 check_k8s_ready drill-b6 web 1 || true
wait_for 60 check_k8s_ready drill-b6-ledger ledger 1 || true
sleep 12
echo
echo "Environment up in namespace drill-b6 (and drill-b6-ledger). The report is in README.md."
echo "Recent web output:"
kc -n drill-b6 logs deploy/web --tail 2 2>/dev/null | sed 's/^/    /'
