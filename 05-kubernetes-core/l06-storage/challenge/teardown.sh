#!/usr/bin/env bash
# l06 teardown: removes everything setup.sh created, claims and volumes included.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m05-l06
# Claims go with the namespace; with reclaim policy Delete their volumes follow.
kc delete namespace "$NS" --ignore-not-found --wait=true
# Any volume left behind (for example one switched to Retain) that belonged to this namespace.
for pv in $(kc get pv -o jsonpath="{range .items[?(@.spec.claimRef.namespace=='$NS')]}{.metadata.name}{' '}{end}" 2>/dev/null); do
    kc delete pv "$pv" --ignore-not-found
done
echo "namespace $NS removed."
