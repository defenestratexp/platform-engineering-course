#!/usr/bin/env bash
# l05 teardown: removes container m22-l05 (and with it everything listening on
# 127.0.0.1:18522) and the copied config. MY-NOTES.md is untouched.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
docker rm -f m22-l05 >/dev/null 2>&1 || true
rm -rf "$DRILL_DIR/work"
echo "container m22-l05 removed."
