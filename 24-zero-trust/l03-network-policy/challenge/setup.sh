#!/usr/bin/env bash
# l03 setup: creates namespaces m24-l03 (the shop), m24-l03-tools (a debug tool) and
# m24-l03-ext (a probe standing in for the rest of the cluster), deploys the pods, copies
# the team's policies to work/policies.yaml and applies them.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NAMESPACES="m24-l03 m24-l03-tools m24-l03-ext"
for ns in $NAMESPACES; do
    if kc get namespace "$ns" >/dev/null 2>&1; then
        echo "namespace $ns already exists; run ./teardown.sh first for a clean start." >&2
        exit 1
    fi
done
if [ -d "$DRILL_DIR/work" ] && [ -z "${KEEP_WORK:-}" ]; then
    echo "work/ already exists. For a fresh start: rm -rf work && ./setup.sh" >&2
    echo "To set up again with your own work/policies.yaml: KEEP_WORK=1 ./setup.sh" >&2
    exit 1
fi
mkdir -p "$DRILL_DIR/work"
[ -f "$DRILL_DIR/work/policies.yaml" ] || cp "$DRILL_DIR/starter/policies.yaml" "$DRILL_DIR/work/policies.yaml"

for ns in $NAMESPACES; do
    kc create namespace "$ns" >/dev/null
    kc label namespace "$ns" course=platform-engineering >/dev/null
done
# Both the shop and its tools namespace belong to the shop team.
kc label namespace m24-l03 team=shop >/dev/null
kc label namespace m24-l03-tools team=shop >/dev/null
kc apply -f "$DRILL_DIR/manifests/apps.yaml" >/dev/null
kc apply -f "$DRILL_DIR/work/policies.yaml" >/dev/null
kc -n m24-l03 rollout status deploy/frontend --timeout=120s >/dev/null
kc -n m24-l03 rollout status deploy/api --timeout=120s >/dev/null
kc -n m24-l03 rollout status deploy/db --timeout=120s >/dev/null
kc -n m24-l03-tools rollout status deploy/debug --timeout=120s >/dev/null
kc -n m24-l03-ext rollout status deploy/probe --timeout=120s >/dev/null
echo "The shop is running in m24-l03 with the policies in work/policies.yaml applied. Read README.md."
