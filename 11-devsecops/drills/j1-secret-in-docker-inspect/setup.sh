#!/usr/bin/env bash
# Builds the broken environment for j1-secret-in-docker-inspect. Idempotent: tears down
# whatever is running and rebuilds from the files as they are now.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_compose
cd "$DRILL_DIR"
docker compose down -v --remove-orphans --rmi local >/dev/null 2>&1 || true
docker compose --progress quiet up -d --build --wait
echo
echo "Environment up (compose project drill-j1). The report is in README.md."
docker compose ps --format '    {{.Service}}: {{.Status}}'
