#!/usr/bin/env bash
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
docker rm -f e8-quotes >/dev/null 2>&1 || true
rm -rf "$DRILL_DIR/work"
echo "e8 removed."
