#!/usr/bin/env bash
# l03 setup: the shop's manifests (copied to work/manifests/, the team's repo) applied to
# namespace m07-l03.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m07-l03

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
    cp -r "$DRILL_DIR/starter/manifests" "$DRILL_DIR/work/manifests"
fi
kc apply -f "$DRILL_DIR/work/manifests/"
for d in checkout frontend orders; do
    kc -n "$NS" rollout status "deploy/$d" --timeout=120s >/dev/null || true
done
echo
echo "The shop is running in $NS; its repo is work/manifests/. Read README.md."
