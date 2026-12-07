#!/usr/bin/env bash
# l02 setup: a few pods spread over both nodes, in namespace m06-l02.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_docker

if kc get namespace m06-l02 >/dev/null 2>&1; then
    echo "namespace m06-l02 already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
[ "$(kc get nodes --no-headers 2>/dev/null | wc -l)" -ge 2 ] \
    || unrunnable "this lab needs at least two nodes (k3d cluster create practice --agents 1)."
kc create namespace m06-l02 >/dev/null
kc apply -f "$DRILL_DIR/manifests/pods.yaml" >/dev/null
kc -n m06-l02 rollout status deploy/spread --timeout=120s >/dev/null
kc -n m06-l02 wait --for=condition=Ready pod/quiet pod/hostnet --timeout=120s >/dev/null
mkdir -p "$DRILL_DIR/work"
echo
kc -n m06-l02 get pods -o wide
echo
echo "Ready. Write work/inspect.sh; README.md has the contract."
