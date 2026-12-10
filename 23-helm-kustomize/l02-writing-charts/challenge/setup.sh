#!/usr/bin/env bash
# l02 setup: creates namespace m23-l02. The chart is in chart/catalog; nothing is installed
# until you (or verify.sh) install it.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd helm "Install Helm 3.14+ or 4.x (https://helm.sh/docs/intro/install/)."
NS=m23-l02
if kc get namespace "$NS" >/dev/null 2>&1; then
    echo "namespace $NS already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
kc create namespace "$NS" >/dev/null
kc label namespace "$NS" course=platform-engineering >/dev/null
echo "Namespace $NS is ready. Read README.md for the ticket."
