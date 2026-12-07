#!/usr/bin/env bash
# Builds the broken environment for b11-k8s-sa-token-overreach. Idempotent: resets to the broken state.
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
kc delete namespace drill-b11 drill-b11-payments --ignore-not-found --wait=true >/dev/null
cleanup_cluster_scoped
kc apply -f "$DRILL_DIR/manifests/00-namespace.yaml" >/dev/null
kc apply -f "$DRILL_DIR/manifests/" >/dev/null
wait_for 120 check_k8s_ready drill-b11 storefront 2 || true
job=deploy-bot-setup-$(date +%s)
kc -n drill-b11 create job --from=cronjob/deploy-bot "$job" >/dev/null
kc -n drill-b11 wait --for=condition=complete "job/$job" --timeout=90s >/dev/null 2>&1 || true
echo
echo "Environment up in namespaces drill-b11 and drill-b11-payments. The report is in README.md."
echo "Last deploy-bot run:"
kc -n drill-b11 logs "job/$job" --tail 2 2>/dev/null | sed 's/^/    /'
