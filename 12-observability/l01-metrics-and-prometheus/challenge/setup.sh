#!/usr/bin/env bash
# l01 setup: copies the starter files to work/ (git-ignored) and makes sure promtool is
# available (from PATH, or a pinned Prometheus release downloaded once into .cache/).
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over." >&2
else
    cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
    echo "Starter files copied to work/."
fi
TOOLS_WANTED=promtool "$DRILL_DIR/tools.sh"
echo
echo "Next: cd work && promtool test rules tests.yml   (use the path above if promtool is not on PATH)"
