#!/usr/bin/env bash
# f10 setup: deploys the quotes service in namespace f10.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube

if kc get namespace f10 >/dev/null 2>&1; then
    echo "namespace f10 already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
kc create namespace f10
kc -n f10 create configmap quotes-app --from-file=app.py="$DRILL_DIR/manifests/app.py"
kc apply -f "$DRILL_DIR/manifests/quotes.yaml"
echo
echo "Deployed. The ticket is in README.md."
