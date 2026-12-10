#!/usr/bin/env bash
# Deletes the m20-l04 namespaces, stops the fake Cloud Storage API and removes .run/.
# Leaves work/ and .venv/ alone (delete .venv/ yourself for the disk space).
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
RUN="$DRILL_DIR/.run"
if [ -f "$RUN/fakegcs.pid" ]; then
    pid=$(cat "$RUN/fakegcs.pid")
    if kill "$pid" 2>/dev/null; then
        for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 0.3; done
        kill -9 "$pid" 2>/dev/null || true
        echo "stopped the fake Cloud Storage API (PID $pid)"
    fi
fi
rm -rf "$RUN"
if command -v kubectl >/dev/null && kc get --raw /readyz >/dev/null 2>&1; then
    kc delete namespace m20-l04 m20-l04-other --ignore-not-found --wait=true --timeout=120s
else
    echo "cluster $DRILL_KUBE_CONTEXT not reachable; namespaces m20-l04 and m20-l04-other not deleted" >&2
fi
