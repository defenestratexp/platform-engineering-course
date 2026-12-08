#!/usr/bin/env bash
# l01 setup: namespace m13-l01, and the starter module copied to work/ (git-ignored).
# Your work/ is never overwritten: delete it yourself to start over.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m13-l01

if ! kc get namespace "$NS" >/dev/null 2>&1; then
    kc create namespace "$NS"
    kc label namespace "$NS" course=platform-engineering lesson=m13-l01 >/dev/null
fi
if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over."
else
    cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
    echo "Starter module copied to work/."
fi
echo
echo "Namespace $NS is ready. cd work && go build ./... && go run . bump --help"
