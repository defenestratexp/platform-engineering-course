#!/usr/bin/env bash
# f07 setup: builds the starting state in namespace f07.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube

if kc get namespace f07 >/dev/null 2>&1; then
    echo "namespace f07 already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
kc create namespace f07
kc apply -f "$DRILL_DIR/manifests/web.yaml"
echo
echo "Starting state is up. Read README.md for the ticket."
