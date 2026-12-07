#!/usr/bin/env bash
# Stops the f02 compose project and removes work/.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -f "$DRILL_DIR/work/compose.yaml" ]; then
    ( cd "$DRILL_DIR/work" && docker compose down -v --remove-orphans ) >/dev/null 2>&1
fi
docker compose -p f02-tls down -v --remove-orphans >/dev/null 2>&1 || true
rm -rf "$DRILL_DIR/work"
echo "f02 torn down."
