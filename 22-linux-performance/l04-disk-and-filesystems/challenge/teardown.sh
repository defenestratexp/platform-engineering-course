#!/usr/bin/env bash
# l04 teardown: removes container m22-l04 (its tmpfs filesystems go with it) and the
# copied config. MY-NOTES.md is untouched.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
docker rm -f m22-l04 >/dev/null 2>&1 || true
rm -rf "$DRILL_DIR/work"
echo "container m22-l04 removed."
