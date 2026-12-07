#!/usr/bin/env bash
# l03 setup: the echo service, its two Services and a client pod, in namespace m06-l03.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube

if kc get namespace m06-l03 >/dev/null 2>&1; then
    echo "namespace m06-l03 already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
kc create namespace m06-l03 >/dev/null
kc apply -f "$DRILL_DIR/manifests/echo.yaml"
kc -n m06-l03 wait --for=condition=Ready pod/client --timeout=120s >/dev/null
echo
echo "Starting state is up. Read README.md for the ticket."
