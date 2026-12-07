#!/usr/bin/env bash
# Objective pass/fail for s3-cert-expiry-inventory. No self-grading.
#
# Runs solve.py (or solve.sh) against the hidden cases built by gen.py and
# compares the sha256 of its output with the hashes below. Only hashes live
# here, never expected output. Exit 2 if the stub has not been written.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 -c 'import cryptography' 2>/dev/null || unrunnable "the Python 'cryptography' package is needed to build the test certificates (apt install python3-cryptography)."
python3 "$DRILL_DIR/../../../lib/scripting.py" "$DRILL_DIR" <<'HASHES'
sample-30d 36c14123c6cceaa326bf35d528c3e10b28fc650d06cdec6c1a9690b6a8863bc4
sample-0d 02ca1ed99036ed508f6ab7e6bd6b2700c63e5d140bb007c1644ae6d93682a20d
empty-dir 1cdbb78d711f600b5b5e56f5f956fb29bc839e21fb5c2da11ee1f5220b513df7
no-certs 1cdbb78d711f600b5b5e56f5f956fb29bc839e21fb5c2da11ee1f5220b513df7
edges-30d 39de71455219eccdd53ca418393759a7ddf84b75d353c30bc123f4bfaf24f707
edges-0d fe02c883013ac50c8af86b549f1feb79b1fcb1fcb88684cf4693f113a5f35350
edges-wide 1ba2fd6a91f370ff4e62711ae0122392180d7ec7f26035430e9240758ecd0312
HASHES
