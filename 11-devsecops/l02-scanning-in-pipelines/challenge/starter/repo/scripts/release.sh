#!/usr/bin/env bash
# Tags a release and publishes release notes. Reads GH_TOKEN from .env.
set -euo pipefail
cd "$(dirname "$0")/.."
. ./.env
echo "releasing $(git describe --tags --always) with token ${GH_TOKEN:0:4}..."
