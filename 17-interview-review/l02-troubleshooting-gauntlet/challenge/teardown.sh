#!/usr/bin/env bash
# l02 teardown: deletes every gauntlet namespace (label m17-gauntlet=true, or named m17-*)
# and removes the gauntlet's label and taint from every node. Removes work/state.json
# (the run's clock); everything else in work/ and your MY-NOTES.md stay.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube

nss=$( { kc get namespaces -l m17-gauntlet=true -o name; kc get namespaces -o name | grep '^namespace/m17-'; } 2>/dev/null | sort -u)
[ -z "$nss" ] || kc delete $nss --ignore-not-found --wait=true
for n in $(kc get nodes -o jsonpath='{.items[*].metadata.name}'); do
    if kc get node "$n" -o jsonpath='{.spec.taints[*].key}' | grep -qw 'm17-gauntlet/pool'; then
        kc taint nodes "$n" m17-gauntlet/pool- >/dev/null
    fi
    kc label nodes "$n" m17-gauntlet/pool- >/dev/null 2>&1 || true
done
left=$(kc get namespaces -o name | grep -c '^namespace/m17-' || true)
tainted=$(kc get nodes -o jsonpath='{range .items[*]}{.spec.taints[*].key}{"\n"}{end}' | grep -c 'm17-gauntlet' || true)
[ "$left" -eq 0 ] && [ "$tainted" -eq 0 ] || { echo "WARNING: $left m17 namespace(s) or $tainted tainted node(s) remain." >&2; exit 1; }
rm -f "$DRILL_DIR/work/state.json"
echo "Gauntlet namespaces, node labels and taints removed."
