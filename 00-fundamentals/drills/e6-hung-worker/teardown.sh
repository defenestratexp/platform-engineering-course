#!/usr/bin/env bash
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
docker rm -f e6-worker e6-inventory >/dev/null 2>&1 || true
docker network rm e6-net >/dev/null 2>&1 || true
rm -rf "$DRILL_DIR/work"
echo "e6 removed."
