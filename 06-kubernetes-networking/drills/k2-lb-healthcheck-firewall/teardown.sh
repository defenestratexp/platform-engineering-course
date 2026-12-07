#!/usr/bin/env bash
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_compose
cd "$DRILL_DIR"
docker compose down --remove-orphans --rmi local
rm -f firewall/rules.v4 lb/haproxy.cfg
