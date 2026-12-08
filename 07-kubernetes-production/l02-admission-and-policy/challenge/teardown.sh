#!/usr/bin/env bash
# l02 teardown: removes every m07-l02 admission policy and binding FIRST (so nothing can
# block the deletes), then the three namespaces. Leaves work/ alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube

for kind in validatingadmissionpolicybindings validatingadmissionpolicies; do
    for o in $(kc get "$kind" -o name 2>/dev/null | grep -E "/m07-l02-"); do
        kc delete "$o" --ignore-not-found
    done
    kc delete "$kind" -l lesson=m07-l02 --ignore-not-found
done
kc delete namespace m07-l02-apps m07-l02-system m07-l02-sandbox --ignore-not-found --wait=true
left=$(kc get validatingadmissionpolicies,validatingadmissionpolicybindings -o name 2>/dev/null | grep -c "/m07-l02-" || true)
[ "$left" -eq 0 ] || { echo "WARNING: $left m07-l02 policies or bindings remain." >&2; exit 1; }
echo "m07-l02 policies, bindings and namespaces removed."
