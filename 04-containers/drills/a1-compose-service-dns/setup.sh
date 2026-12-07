#!/usr/bin/env bash
# Builds the broken environment for a1-compose-service-dns. Idempotent.
set -euo pipefail
cd "$(dirname "$0")"
docker compose down -v --remove-orphans >/dev/null 2>&1 || true
docker compose up -d
echo
echo "Environment up. The on-call report is in README.md."
echo "Recent orders-api output:"
sleep 6
docker compose logs --tail 4 api 2>/dev/null | sed 's/^/    /'
