#!/usr/bin/env bash
# Builds the broken environment for b7-k8s-rollout-stalled. Idempotent: resets to the broken state.
#
# Deploys the previous release first and waits for it, so the namespace has real
# rollout history, then applies release 2.0 the way the pipeline did.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace drill-b7 --ignore-not-found --wait=true >/dev/null
kc apply -f "$DRILL_DIR/manifests/00-namespace.yaml" -f "$DRILL_DIR/manifests/quota.yaml" >/dev/null
kc apply -f "$DRILL_DIR/previous-release/checkout-api.yaml" >/dev/null
kc -n drill-b7 rollout status deploy/checkout-api --timeout=180s >/dev/null
kc apply -f "$DRILL_DIR/manifests/" >/dev/null
echo "Release 2.0 applied. Waiting the way the pipeline does..."
kc -n drill-b7 rollout status deploy/checkout-api --timeout=20s 2>&1 | tail -1 | sed 's/^/    /' || true
echo
echo "Environment up in namespace drill-b7. The report is in README.md."
