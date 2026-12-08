#!/usr/bin/env bash
# l01 setup: copies the three answer templates to work/ (git-ignored). The assessment
# package (platform description, SSP statements, evidence) stays read-only in package/.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over." >&2
    exit 0
fi
cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
echo "Templates copied to work/: matrix.csv, stride.csv, poam.csv."
echo "Read package/platform.md, package/ssp-controls.yaml and package/evidence/, then fill them in."
