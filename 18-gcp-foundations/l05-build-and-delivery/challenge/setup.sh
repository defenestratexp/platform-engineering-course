#!/usr/bin/env bash
# l05 setup: work/ is the service's repository: the four configs from starter/ plus the app
# (Dockerfile, manifests) from app/. Your work is never overwritten.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 -c 'import yaml' 2>/dev/null || unrunnable "PyYAML is required (pip install --user pyyaml, or your distro's python3-yaml)."
if [ -f "$DRILL_DIR/work/cloudbuild.yaml" ]; then
    echo "work/ already exists; leaving it alone."
else
    mkdir -p "$DRILL_DIR/work"
    cp "$DRILL_DIR"/starter/* "$DRILL_DIR/work/"
    cp -R "$DRILL_DIR/app" "$DRILL_DIR/work/app"
    echo "Copied starter/ and app/ to work/."
fi
echo
echo "Try:  python3 tools/pipecheck.py        (structure and platform rules; -v lists cleanup deletions)"
echo "Then fix work/ and run ./verify.sh"
