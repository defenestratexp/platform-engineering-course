#!/usr/bin/env bash
# l02 teardown: deletes every SPIRE registration entry for m24-l02 workloads, the
# namespaces m24-l02 and m24-l02-sandbox, then deletes the course-zt cluster if no other
# lesson still uses it (pass --keep-cluster to keep it).
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../lib-zt/cluster.sh"
. "$DRILL_DIR/../../../lib/drill.sh"
if zt_exists && zt_reachable; then
    if kc -n spire get pod spire-server-0 >/dev/null 2>&1; then
        ids=$(zt_spire_cli entry show -output json 2>/dev/null | python3 -c '
import json, sys
for e in json.load(sys.stdin).get("entries") or []:
    if e["spiffe_id"]["path"].startswith("/ns/m24-l02"):
        print(e["id"])' 2>/dev/null)
        for id in $ids; do zt_spire_cli entry delete -entryID "$id" >/dev/null 2>&1; done
    fi
    kc delete namespace m24-l02 m24-l02-sandbox --ignore-not-found --wait=true >/dev/null
    echo "m24-l02 registration entries and namespaces removed."
fi
[ "${1:-}" = --keep-cluster ] || zt_down_if_unused
