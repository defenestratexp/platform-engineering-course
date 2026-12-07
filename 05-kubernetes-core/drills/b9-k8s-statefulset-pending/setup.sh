#!/usr/bin/env bash
# Builds the broken environment for b9-k8s-statefulset-pending. Idempotent: resets to the broken state.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace drill-b9 --ignore-not-found --wait=true >/dev/null
# Left over from an earlier attempt, it would make the broken state not broken.
kc delete storageclass fast-ssd --ignore-not-found >/dev/null
kc apply -f "$DRILL_DIR/manifests/" >/dev/null
sleep 10
echo
echo "Environment up in namespace drill-b9. The report is in README.md."
kc -n drill-b9 get pods 2>/dev/null | sed 's/^/    /'
