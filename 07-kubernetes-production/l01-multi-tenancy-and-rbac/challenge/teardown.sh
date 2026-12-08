#!/usr/bin/env bash
# l01 teardown: removes both tenant namespaces and every cluster-scoped object this
# challenge made (name prefix m07-l01- or label lesson=m07-l01). Leaves work/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube

kc delete namespace m07-l01-payments m07-l01-search --ignore-not-found --wait=true
for kind in clusterrolebindings clusterroles; do
    for o in $(kc get "$kind" -o name | grep -E "/m07-l01-"); do kc delete "$o" --ignore-not-found; done
    kc delete "$kind" -l lesson=m07-l01 --ignore-not-found
done
left=$(kc get clusterroles,clusterrolebindings -o name | grep -c "/m07-l01-" || true)
[ "$left" -eq 0 ] || { echo "WARNING: $left m07-l01 cluster-scoped objects remain." >&2; exit 1; }
echo "m07-l01 namespaces and cluster-scoped RBAC removed."
