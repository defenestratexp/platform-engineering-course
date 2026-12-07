#!/usr/bin/env bash
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd jq
# Cluster-scoped leftovers: anything named for the drill, and any
# ClusterRoleBinding that grants to an identity in drill-b11.
cleanup_cluster_scoped() {
    kc get clusterrolebindings -o json 2>/dev/null | jq -r '.items[]
        | select((.metadata.name | test("drill-b11"))
                 or any(.subjects[]?; (.namespace // "") == "drill-b11" or (.name | test("drill-b11"))))
        | .metadata.name' | while read -r n; do kc delete clusterrolebinding "$n" >/dev/null; done || true
    kc get clusterroles -o name 2>/dev/null | grep 'drill-b11' | while read -r n; do kc delete "$n" >/dev/null; done || true
}
kc delete namespace drill-b11 drill-b11-payments --ignore-not-found --wait=true
cleanup_cluster_scoped
