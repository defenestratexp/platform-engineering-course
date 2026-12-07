#!/usr/bin/env bash
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
docker rm -f e4-ledger-host >/dev/null 2>&1 || true
rm -rf "$DRILL_DIR/build" "$DRILL_DIR/.state"
echo "e4 removed."
