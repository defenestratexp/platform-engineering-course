#!/usr/bin/env bash
# l04 setup: creates (or reuses) the k3d cluster course-zt with Istio, then deploys the
# ledger and its callers into m24-l04 (sidecar injection on) and a legacy client into
# m24-l04-legacy (no sidecar), and applies the team's security config from
# work/security.yaml (copied from starter/).
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../lib-zt/cluster.sh"
. "$DRILL_DIR/../../../lib/drill.sh"
if [ -d "$DRILL_DIR/work" ] && [ -z "${KEEP_WORK:-}" ]; then
    echo "work/ already exists. For a fresh start: ./teardown.sh && rm -rf work && ./setup.sh" >&2
    echo "To set up again with your own work/security.yaml: KEEP_WORK=1 ./setup.sh" >&2
    exit 1
fi
zt_up
for ns in m24-l04 m24-l04-legacy; do
    if kc get namespace "$ns" >/dev/null 2>&1; then
        echo "namespace $ns already exists on $ZT_CLUSTER; run ./teardown.sh first for a clean start." >&2
        exit 1
    fi
done
zt_istio
mkdir -p "$DRILL_DIR/work"
[ -f "$DRILL_DIR/work/security.yaml" ] || cp "$DRILL_DIR/starter/security.yaml" "$DRILL_DIR/work/security.yaml"

kc create namespace m24-l04 >/dev/null
kc label namespace m24-l04 course=platform-engineering istio-injection=enabled >/dev/null
kc create namespace m24-l04-legacy >/dev/null
kc label namespace m24-l04-legacy course=platform-engineering >/dev/null
kc apply -f "$DRILL_DIR/manifests/apps.yaml" >/dev/null
kc apply -f "$DRILL_DIR/work/security.yaml" >/dev/null
echo "Waiting for the workloads (the first run pulls the Istio proxy and Python images)..."
for d in ledger orders reports web; do
    kc -n m24-l04 rollout status "deploy/$d" --timeout=300s >/dev/null \
        || { echo "deployment m24-l04/$d did not become ready" >&2; exit 1; }
done
kc -n m24-l04-legacy rollout status deploy/legacy --timeout=300s >/dev/null
echo
echo "The ledger is running in m24-l04 on cluster $ZT_CLUSTER (context $DRILL_KUBE_CONTEXT)."
echo "Your file is work/security.yaml. Read README.md."
