#!/usr/bin/env bash
# Builds the broken environment for i3-dns-ndots-latency. Idempotent: resets to the broken state.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
KUBE_DNS=$(kc -n kube-system get svc kube-dns -o jsonpath='{.spec.clusterIP}')
kc delete namespace drill-i3 --ignore-not-found --wait=true >/dev/null
for f in "$DRILL_DIR"/manifests/*.yaml; do
    sed "s/__KUBE_DNS__/$KUBE_DNS/" "$f"
    echo "---"
done | kc apply -f - >/dev/null
kc -n drill-i3 rollout status deploy/dns-audit --timeout=120s >/dev/null
kc -n drill-i3 rollout status deploy/checkout --timeout=120s >/dev/null
sleep 6
echo
echo "Environment up in namespace drill-i3. The report is in README.md."
echo "Recent checkout output:"
kc -n drill-i3 logs deploy/checkout --tail 4 2>/dev/null | sed 's/^/    /'
