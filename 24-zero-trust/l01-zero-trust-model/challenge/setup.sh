#!/usr/bin/env bash
# l01 setup: copies the starting policy to work/policy.toml. Nothing else: no cluster,
# no network, only Python 3.11+.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 -c 'import tomllib' 2>/dev/null || unrunnable "python3 is older than 3.11 (no tomllib)."
if [ -f "$DRILL_DIR/work/policy.toml" ]; then
    echo "work/policy.toml already exists; delete it for a fresh start." >&2
    exit 1
fi
mkdir -p "$DRILL_DIR/work"
cp "$DRILL_DIR/starter/policy.toml" "$DRILL_DIR/work/policy.toml"
echo "work/policy.toml is ready. Try: python3 pdp.py --policy work/policy.toml examples/remote-wiki.json"
