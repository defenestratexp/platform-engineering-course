#!/usr/bin/env bash
# l04 teardown: deletes namespaces m24-l04 and m24-l04-legacy and every cluster-scoped
# m24-l04-* admission object, then deletes the course-zt cluster if no other lesson still
# uses it (pass --keep-cluster to keep it). Leaves work/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../lib-zt/cluster.sh"
. "$DRILL_DIR/../../../lib/drill.sh"
if zt_exists && zt_reachable; then
    kc delete namespace m24-l04 m24-l04-legacy --ignore-not-found --wait=true >/dev/null
    for kind in validatingadmissionpolicybindings validatingadmissionpolicies; do
        for o in $(kc get "$kind" -o name 2>/dev/null | grep '/m24-l04'); do
            kc delete "$o" --ignore-not-found >/dev/null
        done
    done
    echo "namespaces m24-l04, m24-l04-legacy and the m24-l04* admission policies removed."
fi
[ "${1:-}" = --keep-cluster ] || zt_down_if_unused
