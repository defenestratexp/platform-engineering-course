#!/usr/bin/env bash
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_compose
cd "$DRILL_DIR"
docker compose down -v --remove-orphans --rmi local
