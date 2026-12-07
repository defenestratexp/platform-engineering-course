#!/usr/bin/env bash
# Builds the broken environment for b4-k8s-probe-timeout. Idempotent: resets to the broken state.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace drill-b4 --ignore-not-found --wait=true >/dev/null
kc apply -f "$DRILL_DIR/manifests/" >/dev/null
wait_for 120 check_k8s_ready drill-b4 storefront-traffic 4 || true
sleep 30
echo
echo "Environment up in namespace drill-b4. The report is in README.md."
echo "pricing-api right now:"
kc -n drill-b4 get pods -l app.kubernetes.io/name=pricing-api 2>/dev/null | sed 's/^/    /'
