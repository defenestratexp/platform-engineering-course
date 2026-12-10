#!/usr/bin/env bash
# l05 teardown: removes the m19-l05-* namespaces and any m19-l05-* ClusterSecretStore, then
# deletes the course-m19 cluster if no other lesson still uses it (pass --keep-cluster to
# keep it). Leaves work/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../lib-m19/cluster.sh"
. "$DRILL_DIR/../../../lib/drill.sh"
if m19_exists && m19_reachable; then
    for o in $(kc get clustersecretstores.external-secrets.io -o name 2>/dev/null | grep '/m19-l05-'); do
        kc delete "$o" --ignore-not-found >/dev/null
    done
    kc delete namespace m19-l05-payments m19-l05-catalog m19-l05-sm --ignore-not-found --wait=true >/dev/null
    echo "namespaces m19-l05-* and the m19-l05-* ClusterSecretStores removed."
fi
[ "${1:-}" = --keep-cluster ] || m19_down_if_unused
