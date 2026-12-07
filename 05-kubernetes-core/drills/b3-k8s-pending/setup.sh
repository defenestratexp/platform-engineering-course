#!/usr/bin/env bash
# Builds the broken environment for b3-k8s-pending. Idempotent: resets to the broken state.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace drill-b3 --ignore-not-found --wait=true >/dev/null
kc apply -f "$DRILL_DIR/manifests/" >/dev/null
sleep 5
echo
echo "Environment up in namespace drill-b3. The report is in README.md."
echo "Current pods:"
kc -n drill-b3 get pods 2>/dev/null | sed 's/^/    /'
