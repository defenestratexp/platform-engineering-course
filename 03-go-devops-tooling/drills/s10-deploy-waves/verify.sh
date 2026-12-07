#!/usr/bin/env bash
# Objective pass/fail for s10-deploy-waves. No self-grading.
#
# Runs solve.py against the hidden cases built by gen.py and compares the sha256
# of its output with the hashes below. Only hashes live here, never expected
# output. Exit 2 if the stub has not been written.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 "$DRILL_DIR/../../../lib/scripting.py" "$DRILL_DIR" <<'HASHES'
sample 396f5f797d83ba9d7d4f50f9cb891204a3bbd12f01bf3e28f246de33a0e200b6
empty 5496e3eb758eed43b0caddd3955db6c9f8c49903b85aafd888d92e0e73fca39a
independent 615df5cc327e6cb69dc851871150c6581b6f26165f9b494e219c8baa98f31860
whitespace 1305c769f8901cb4e98aedc9f0e736a92557c238240df9d121a07dabdd78a218
cycle 70e70424064c01ff9b4c47f5736db628ffda31a3fd29a3064210644666a5342e
unknown 583d71a442ce1c11b0c00a7ab9740fc891251818e1bb5d248277ac8473e48d79
random 883721c292427e96773a73dd1048c0e64d0062adc52e3a7dd508c0c4c65b25b7
chain 2d7cedde9b62ccfb402e4bc17714dbe7f44473a4ba7ecd848135fc54784744ec
big 308814bcaaed5baa59fc0771d9e0584e12e02197dd232a0c5215c03dc3431190
HASHES
