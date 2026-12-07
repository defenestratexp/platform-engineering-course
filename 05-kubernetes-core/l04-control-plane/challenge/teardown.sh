#!/usr/bin/env bash
# l04 teardown: removes the namespace, and the node labels and taint setup.sh added.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd jq
kc delete namespace m05-l04 --ignore-not-found --wait=true
for n in $(kc get nodes -o jsonpath='{.items[*].metadata.name}'); do
    kc label node "$n" course.example.com/zone- course.example.com/disk- >/dev/null 2>&1
    if kc get node "$n" -o json | jq -e '.spec.taints[]? | select(.key == "course.example.com/maintenance")' >/dev/null; then
        kc taint node "$n" course.example.com/maintenance- >/dev/null
    fi
done
left=$(kc get nodes -o json | jq -r '[.items[] | select((.metadata.labels | keys | any(startswith("course.example.com/"))) or any(.spec.taints[]?; .key | startswith("course.example.com/"))) | .metadata.name] | join(" ")')
if [ -n "$left" ]; then
    echo "WARNING: course.example.com labels or taints still on: $left" >&2
    exit 1
fi
echo "namespace m05-l04 removed; node labels and taint removed."
