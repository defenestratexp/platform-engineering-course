#!/usr/bin/env bash
# l06 setup: copies the current alert rules to work/cert-alerts.yml and fetches promtool
# (pinned) if it is not on PATH. Nothing runs in the background.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$DRILL_DIR"
if [ -e work/cert-alerts.yml ]; then
    echo "work/cert-alerts.yml already exists; keeping it. For a fresh start: rm -rf work && ./setup.sh" >&2
else
    mkdir -p work
    cp starter/cert-alerts.yml work/cert-alerts.yml
fi
./tools.sh
echo
echo "The rules to rework are in work/cert-alerts.yml. Read README.md."
