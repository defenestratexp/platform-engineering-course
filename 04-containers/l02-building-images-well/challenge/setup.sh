#!/usr/bin/env bash
# l02 setup: copies starter/ (the service, its Dockerfile, a dev .env) to work/. Nothing runs.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over." >&2
    exit 0
fi
cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
echo "Starter copied to work/. Try: cd work && docker build -t course-m04-l02-geoip:dev ."
