#!/usr/bin/env bash
# Objective pass/fail for s4-inventory-drift. No self-grading.
#
# Runs solve.py against the hidden cases built by gen.py and compares the sha256
# of its output with the hashes below. Only hashes live here, never expected
# output. Exit 2 if the stub has not been written.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 "$DRILL_DIR/../../../lib/scripting.py" "$DRILL_DIR" <<'HASHES'
sample e7e52abc9671c994fa6550ca059c6510ae88dd8a4ec69e027d3cd4373691bb4b
all-ok 0baf93ec22a8fd56076fbacb23c5d8e936babae8c30b6ad9c54ee346077ee59c
empty-sections be266ccdf5f160f668f62ccd0ff41b57a67a2eb8ae19feafe7ba13ba077853c6
nothing-running c774e74338a13fb09476d00c9233feb0dedeea10672b8d9ccc31c151ba7bd0ae
edge 85025da55f24a0292873c2b1df3757dc3083e7d831adef050c3d0da372866412
medium 2ae75ab0e360a70c5d7c9c19eb9319a68b6fcf3c39712bdc51234fb0e923fefc
big 99c5ee1399b5ebe2ce22053a1e3d984473b8f39f7fd7d500bee517d035909924
HASHES
