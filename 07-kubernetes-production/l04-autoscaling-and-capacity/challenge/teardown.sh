#!/usr/bin/env bash
# l04 teardown: removes the namespace and every PriorityClass named m07-l04-* (or labelled
# lesson=m07-l04). Leaves work/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace m07-l04 --ignore-not-found --wait=true
for o in $(kc get priorityclasses -o name | grep -E "/m07-l04-"); do kc delete "$o" --ignore-not-found; done
kc delete priorityclasses -l lesson=m07-l04 --ignore-not-found
left=$(kc get priorityclasses -o name | grep -c "/m07-l04-" || true)
[ "$left" -eq 0 ] || { echo "WARNING: $left m07-l04 PriorityClasses remain." >&2; exit 1; }
echo "namespace m07-l04 and its PriorityClasses removed."
