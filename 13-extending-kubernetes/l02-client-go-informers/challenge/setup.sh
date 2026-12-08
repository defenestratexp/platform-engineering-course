#!/usr/bin/env bash
# l02 setup: namespace m13-l02 with three Deployments and a stale inventory ConfigMap
# (manifests/fixtures.yaml), and the starter module copied to work/ (git-ignored).
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m13-l02

if ! kc get namespace "$NS" >/dev/null 2>&1; then
    kc create namespace "$NS"
    kc label namespace "$NS" course=platform-engineering lesson=m13-l02 >/dev/null
fi
kc -n "$NS" apply -f "$DRILL_DIR/manifests/fixtures.yaml"
if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over."
else
    cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
    echo "Starter module copied to work/."
fi
echo
echo "Namespace $NS is ready. cd work && go run . --namespace $NS"
