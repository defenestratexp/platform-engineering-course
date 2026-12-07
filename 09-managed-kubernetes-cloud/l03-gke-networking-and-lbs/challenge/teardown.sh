#!/usr/bin/env bash
# l03 teardown: removes work/ and namespace m09-l03.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
if command -v kubectl >/dev/null 2>&1 && kc get --raw /readyz >/dev/null 2>&1; then
    kc delete namespace m09-l03 --ignore-not-found --wait=false >/dev/null
fi
rm -rf "$DRILL_DIR/work"
echo "work/ and namespace m09-l03 removed."
