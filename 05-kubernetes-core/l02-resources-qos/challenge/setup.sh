#!/usr/bin/env bash
# l02 setup: namespace policy, then the ledger stack, in namespace m05-l02.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube

NS=m05-l02
if kc get namespace "$NS" >/dev/null 2>&1; then
    echo "namespace $NS already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
kc create namespace "$NS"
kc -n "$NS" apply -f "$DRILL_DIR/manifests/policy.yaml"
kc -n "$NS" apply -f "$DRILL_DIR/manifests/ledger.yaml"
echo
echo "Starting state is up. Give it a minute or two to show its symptoms, then read README.md."
