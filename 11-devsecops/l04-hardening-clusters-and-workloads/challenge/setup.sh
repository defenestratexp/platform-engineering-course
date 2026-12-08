#!/usr/bin/env bash
# l04 setup: namespace m11-l04 with Pod Security "restricted" enforced, the platform's
# ConfigMaps and the syncer's ServiceAccount and Role, an edge namespace m11-l04-edge (a
# stand-in ingress client and something "outside"), and the four workloads as they were
# before the hardening baseline (copied to work/ and applied: their pods will be rejected).
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube

for ns in m11-l04 m11-l04-edge; do
    if kc get namespace "$ns" >/dev/null 2>&1; then
        echo "namespace $ns already exists; run ./teardown.sh first for a clean start." >&2
        exit 1
    fi
done
if [ -d "$DRILL_DIR/work" ] && [ -z "${KEEP_WORK:-}" ]; then
    echo "work/ already exists. For a fresh start: rm -rf work && ./setup.sh" >&2
    echo "To set up again with your own copy of work/: KEEP_WORK=1 ./setup.sh" >&2
    exit 1
fi

kc create namespace m11-l04-edge >/dev/null
kc label namespace m11-l04-edge course=platform-engineering >/dev/null
kc create namespace m11-l04 >/dev/null
kc label namespace m11-l04 course=platform-engineering \
    pod-security.kubernetes.io/enforce=restricted \
    pod-security.kubernetes.io/enforce-version=latest \
    pod-security.kubernetes.io/warn=restricted \
    pod-security.kubernetes.io/audit=restricted >/dev/null
kc apply -f "$DRILL_DIR/manifests/platform.yaml" >/dev/null

if [ ! -d "$DRILL_DIR/work" ]; then
    cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
fi
echo "Applying work/ (expect Pod Security warnings: that is the starting point):"
kc apply -f "$DRILL_DIR/work/" || true
echo
echo "Namespaces m11-l04 and m11-l04-edge are ready. Read README.md."
