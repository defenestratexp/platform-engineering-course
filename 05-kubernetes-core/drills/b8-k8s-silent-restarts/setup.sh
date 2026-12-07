#!/usr/bin/env bash
# Builds the broken environment for b8-k8s-silent-restarts. Idempotent: resets to the broken state.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace drill-b8 --ignore-not-found --wait=true >/dev/null
kc apply -f "$DRILL_DIR/manifests/00-namespace.yaml" >/dev/null
kc apply -f "$DRILL_DIR/manifests/" >/dev/null
restarted() { [ "$(kc -n drill-b8 get pods -l app.kubernetes.io/name=cache-warmer -o jsonpath='{.items[0].status.containerStatuses[0].restartCount}' 2>/dev/null)" -ge 1 ]; }
wait_for 180 restarted || true
echo
echo "Environment up in namespace drill-b8. The report is in README.md."
kc -n drill-b8 get pods 2>/dev/null | sed 's/^/    /'
