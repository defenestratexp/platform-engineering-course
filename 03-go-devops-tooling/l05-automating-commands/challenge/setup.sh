#!/usr/bin/env bash
# Copies the starter module (with its vendor/ directory) into work/, where you do the
# challenge. Your work/ is never overwritten: delete it yourself if you want to start over.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over." >&2
    exit 0
fi
cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
echo "Starter module copied to work/. cd work && go build -o rollout . && ./rollout hosts.example.txt echo"
