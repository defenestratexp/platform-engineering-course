#!/usr/bin/env bash
# l03 teardown: stops ledger and deletes the generated PKI and configuration
# (work/, .state/, .run/). MY-NOTES.md is left alone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$DRILL_DIR"
[ -x ./serve.sh ] && ./serve.sh stop >/dev/null 2>&1
rm -rf work .state .run
echo "ledger stopped; work/, .state/ and .run/ removed."
