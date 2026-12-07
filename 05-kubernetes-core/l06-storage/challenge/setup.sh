#!/usr/bin/env bash
# l06 setup: builds the starting state in namespace m05-l06.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m05-l06

if kc get namespace "$NS" >/dev/null 2>&1; then
    echo "namespace $NS already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
kc create namespace "$NS"
kc apply -f "$DRILL_DIR/manifests/notes.yaml"
echo
echo "Starting state is up. Read README.md for the ticket."
