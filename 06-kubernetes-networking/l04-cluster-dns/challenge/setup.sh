#!/usr/bin/env bash
# l04 setup: the namespace resolver (ns-dns), inventory and orders, in namespace m06-l04.
# The manifests you apply and edit are rendered into work/ with this cluster's addresses.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m06-l04

if kc get namespace "$NS" >/dev/null 2>&1; then
    echo "namespace $NS already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
KUBE_DNS=$(kc -n kube-system get svc kube-dns -o jsonpath='{.spec.clusterIP}')
[ -n "$KUBE_DNS" ] || unrunnable "cannot find the cluster DNS Service (kube-system/kube-dns)."

kc create namespace "$NS" >/dev/null
mkdir -p "$DRILL_DIR/work"
sed "s/__KUBE_DNS__/$KUBE_DNS/" "$DRILL_DIR/manifests/10-ns-dns.yaml" > "$DRILL_DIR/work/10-ns-dns.yaml"
kc apply -f "$DRILL_DIR/work/10-ns-dns.yaml" >/dev/null
NS_DNS=$(kc -n "$NS" get svc ns-dns -o jsonpath='{.spec.clusterIP}')
cp "$DRILL_DIR/manifests/20-inventory.yaml" "$DRILL_DIR/work/20-inventory.yaml"
sed "s/__NS_DNS__/$NS_DNS/" "$DRILL_DIR/manifests/30-orders.yaml" > "$DRILL_DIR/work/30-orders.yaml"
kc apply -f "$DRILL_DIR/work/20-inventory.yaml" -f "$DRILL_DIR/work/30-orders.yaml" >/dev/null

kc -n "$NS" rollout status deploy/ns-dns --timeout=120s >/dev/null
kc -n "$NS" rollout status statefulset/inventory --timeout=120s >/dev/null
kc -n "$NS" rollout status deploy/orders --timeout=180s >/dev/null
sleep 8
echo
echo "Up in namespace $NS (ns-dns is $NS_DNS). Manifests are in work/. The ticket is in README.md."
echo "Recent orders output:"
kc -n "$NS" logs deploy/orders --tail 3 2>/dev/null | sed 's/^/    /'
