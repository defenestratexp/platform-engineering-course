#!/usr/bin/env bash
# l04 setup: api (with its HPA), ledger and batch in namespace m07-l04, from the files
# copied to work/.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m07-l04
kc top nodes >/dev/null 2>&1 || unrunnable "the metrics API isn't answering (kubectl top nodes). k3s ships metrics-server; is it running in kube-system?"

if kc get namespace "$NS" >/dev/null 2>&1; then
    echo "namespace $NS already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
if [ -d "$DRILL_DIR/work" ] && [ -z "${KEEP_WORK:-}" ]; then
    echo "work/ already exists. For a fresh start: rm -rf work && ./setup.sh" >&2
    echo "To set up again with your own copy of work/: KEEP_WORK=1 ./setup.sh" >&2
    exit 1
fi
kc create namespace "$NS"
kc label namespace "$NS" course=platform-engineering
if [ ! -d "$DRILL_DIR/work" ]; then
    mkdir -p "$DRILL_DIR/work"
    cp "$DRILL_DIR"/starter/*.yaml "$DRILL_DIR/work/"
fi
kc apply -f "$DRILL_DIR/work/"
echo
echo "Workloads are up in $NS; their manifests are in work/. Read README.md."
