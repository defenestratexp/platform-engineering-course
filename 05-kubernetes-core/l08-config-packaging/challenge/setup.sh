#!/usr/bin/env bash
# l08 setup: installs the greeter chart as release "greeter" in namespace m05-l08.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd helm "Install Helm 3 (https://helm.sh/docs/intro/install/)."
NS=m05-l08

if kc get namespace "$NS" >/dev/null 2>&1; then
    echo "namespace $NS already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
kc create namespace "$NS"
helm --kube-context "$DRILL_KUBE_CONTEXT" -n "$NS" install greeter "$DRILL_DIR/chart/greeter" \
    --set apiToken=tok-setup-0001 --wait --timeout 180s
echo
echo "Release greeter is installed. Read README.md for the ticket."
