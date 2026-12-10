#!/usr/bin/env bash
# Stops the fake API and removes .run/. Leaves work/ and .venv/ alone
# (delete .venv/ yourself if you want the disk space back).
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
RUN="$DRILL_DIR/.run"
if [ -f "$RUN/fakeapi.pid" ]; then
    pid=$(cat "$RUN/fakeapi.pid")
    if kill "$pid" 2>/dev/null; then
        for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 0.3; done
        kill -9 "$pid" 2>/dev/null || true
        echo "stopped the fake API (PID $pid)"
    fi
fi
rm -rf "$RUN"
