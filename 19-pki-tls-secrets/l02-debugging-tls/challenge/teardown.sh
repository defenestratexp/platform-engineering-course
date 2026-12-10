#!/usr/bin/env bash
# l02 teardown: stops every endpoint, removes the test image, and deletes the generated
# PKI (work/, .state/, .run/). MY-NOTES.md is left alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$DRILL_DIR"
[ -x ./serve.sh ] && ./serve.sh stop >/dev/null 2>&1
if command -v docker >/dev/null 2>&1; then
    docker image rm -f m19-l02-inventory-sync:verify >/dev/null 2>&1 || true
fi
rm -rf work .state .run
echo "l02 endpoints stopped; work/, .state/ and .run/ removed."
