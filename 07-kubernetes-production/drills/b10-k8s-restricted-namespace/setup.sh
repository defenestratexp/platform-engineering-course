#!/usr/bin/env bash
# Builds the broken environment for b10-k8s-restricted-namespace. Idempotent: resets to the broken state.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace drill-b10 --ignore-not-found --wait=true >/dev/null
kc apply -f "$DRILL_DIR/manifests/00-namespace.yaml" >/dev/null
# The baseline warns on apply; that is part of the drill, but setup should not
# print the answer, so the warnings are swallowed here.
kc apply -f "$DRILL_DIR/manifests/" >/dev/null 2>&1
wait_for 90 check_k8s_ready drill-b10 uptime-check 1 || true
sleep 8
echo
echo "Environment up in namespace drill-b10. The report is in README.md."
echo "Recent uptime-check output:"
kc -n drill-b10 logs deploy/uptime-check --tail 2 2>/dev/null | sed 's/^/    /'
