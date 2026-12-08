#!/usr/bin/env bash
# l05 setup: the notes service in m07-l05, with data written to its volume, and the
# backup/restore skeletons copied to work/.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m07-l05

for ns in "$NS" "$NS-restore"; do
    if kc get namespace "$ns" >/dev/null 2>&1; then
        echo "namespace $ns already exists; run ./teardown.sh first for a clean start." >&2
        exit 1
    fi
done
if [ -d "$DRILL_DIR/work" ] && [ -z "${KEEP_WORK:-}" ]; then
    echo "work/ already exists. For a fresh start: rm -rf work && ./setup.sh" >&2
    echo "To set up again with your own copy of work/: KEEP_WORK=1 ./setup.sh" >&2
    exit 1
fi

rand() { head -c 64 /dev/urandom | od -An -tx1 | tr -d ' \n' | cut -c1-"$1"; }
kc create namespace "$NS"
kc label namespace "$NS" course=platform-engineering
kc -n "$NS" create secret generic notes-token --from-literal=token="tok-$(rand 24)"
kc apply -f "$DRILL_DIR/manifests/notes.yaml"
kc -n "$NS" rollout status deploy/notes --timeout=180s
kc -n "$NS" exec deploy/notes -- sh -c "
    echo 'notes-$(rand 12)' > /data/index.html
    mkdir -p /data/archive
    echo 'archived-$(rand 12)' > /data/archive/2026-q3.txt"

if [ ! -d "$DRILL_DIR/work" ]; then
    mkdir -p "$DRILL_DIR/work"
    cp "$DRILL_DIR"/starter/*.sh "$DRILL_DIR/work/"
    chmod +x "$DRILL_DIR"/work/*.sh
fi
echo
echo "notes is running in $NS with data on its volume. Your scripts go in work/. Read README.md."
