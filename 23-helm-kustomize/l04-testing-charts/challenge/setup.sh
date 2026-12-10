#!/usr/bin/env bash
# l04 setup: creates namespace m23-l04 and copies the starter CI script to work/ci.sh.
# Run ./tools.sh to fetch kubeconform and helm-unittest if you don't have them.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd helm "Install Helm 3.14+ or 4.x (https://helm.sh/docs/intro/install/)."
NS=m23-l04
if kc get namespace "$NS" >/dev/null 2>&1; then
    echo "namespace $NS already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
kc create namespace "$NS" >/dev/null
kc label namespace "$NS" course=platform-engineering >/dev/null
if [ ! -d "$DRILL_DIR/work" ]; then
    mkdir -p "$DRILL_DIR/work"
    cp "$DRILL_DIR/starter/ci.sh" "$DRILL_DIR/work/ci.sh"
    chmod +x "$DRILL_DIR/work/ci.sh"
fi
echo "Namespace $NS is ready; your CI script is work/ci.sh. Read README.md."
