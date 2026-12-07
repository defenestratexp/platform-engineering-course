#!/usr/bin/env bash
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
docker rm -f e7-ingest >/dev/null 2>&1 || true
rm -rf "$DRILL_DIR/.state"
echo "e7 removed."
