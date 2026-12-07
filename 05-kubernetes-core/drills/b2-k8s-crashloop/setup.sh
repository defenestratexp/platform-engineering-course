#!/usr/bin/env bash
# Builds the broken environment for b2-k8s-crashloop. Idempotent: resets to the broken state.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace drill-b2 --ignore-not-found --wait=true >/dev/null
kc apply -f "$DRILL_DIR/manifests/" >/dev/null
sleep 10
echo
echo "Environment up in namespace drill-b2. The report is in README.md."
echo "Current pods:"
kc -n drill-b2 get pods 2>/dev/null | sed 's/^/    /'
