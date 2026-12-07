#!/usr/bin/env bash
# Builds the broken environment for b12-k8s-canary-split. Idempotent: resets to the broken state.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace drill-b12 --ignore-not-found --wait=true >/dev/null
for f in 00-namespace web-stable web-canary; do
    kc apply -f "$DRILL_DIR/manifests/$f.yaml" >/dev/null
done
wait_for 120 check_k8s_ready drill-b12 web-stable 4 || true
wait_for 120 check_k8s_ready drill-b12 web-canary 4 || true
kc apply -f "$DRILL_DIR/manifests/loadgen.yaml" >/dev/null
wait_for 60 check_k8s_ready drill-b12 loadgen 1 || true
sleep 12
echo
echo "Environment up in namespace drill-b12. The report is in README.md."
echo "Canary dashboard (loadgen) so far:"
kc -n drill-b12 logs deploy/loadgen --tail 2 2>/dev/null | sed 's/^/    /'
