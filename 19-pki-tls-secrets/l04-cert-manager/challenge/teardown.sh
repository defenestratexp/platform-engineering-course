#!/usr/bin/env bash
# l04 teardown: removes namespace m19-l04, the m19-l04-* ClusterIssuers, and any m19-l04-*
# Certificates and Secrets in the cert-manager namespace; then deletes the course-m19
# cluster if no other lesson still uses it (pass --keep-cluster to keep it).
# Leaves work/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../lib-m19/cluster.sh"
. "$DRILL_DIR/../../../lib/drill.sh"
NS=m19-l04
if m19_exists && m19_reachable; then
    kc delete namespace "$NS" --ignore-not-found --wait=true >/dev/null
    for kind in certificates.cert-manager.io secrets; do
        for o in $(kc -n cert-manager get "$kind" -o name 2>/dev/null | grep '/m19-l04-'); do
            kc -n cert-manager delete "$o" --ignore-not-found >/dev/null
        done
    done
    for o in $(kc get clusterissuers.cert-manager.io -o name 2>/dev/null | grep '/m19-l04-'); do
        kc delete "$o" --ignore-not-found >/dev/null
    done
    echo "namespace $NS and the m19-l04-* cluster objects removed."
fi
[ "${1:-}" = --keep-cluster ] || m19_down_if_unused
