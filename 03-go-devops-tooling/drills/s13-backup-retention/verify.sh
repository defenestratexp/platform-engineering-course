#!/usr/bin/env bash
# Objective pass/fail for s13-backup-retention. No self-grading.
#
# Runs solve.sh against the hidden cases built by gen.py and compares the sha256
# of its output with the hashes below. Only hashes live here, never expected
# output. Exit 2 if the stub has not been written.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
require_cmd bash
python3 "$DRILL_DIR/../../../lib/scripting.py" "$DRILL_DIR" <<'HASHES'
sample 071b303305e0fe0d8702f1992da7e1489c33fa45a3c1508c56c299422628389e
sample-k3 3682817347c0147325a53ea573bc2596155f3fe68e8522d034082c5cde7568d2
dry-run 16bc9a06b99ebe1746a6156550d3041a5f081a1ff816e143c121c049d848edcf
flags-order 76aa106e3d27dcaa270e06f0dbbb973cf4d7639f520214be58bf6e464a80d52b
keep-all 07e37b809b7a4a322d4bf499ccdc18482c7c1a92aad43ea7c2eeeddf21de0226
empty f1705759b4fb3546c2eef7884218abf78a37f4d79ca8f67b86cc0307d4c5c05a
edge 945d7f01acbb31d429d24fb82d008dab9a52120c2cb3a5c86604500a061e5f7b
random 112b73d87082ab988274c23855db0eb468a999f20d50f2b007c5cc89b273b910
bad-keep-zero cffd2e36811dfd7c46e7675f0faa5af1725858f1a7126142006e58dabdf65602
bad-keep-word cffd2e36811dfd7c46e7675f0faa5af1725858f1a7126142006e58dabdf65602
bad-flag cffd2e36811dfd7c46e7675f0faa5af1725858f1a7126142006e58dabdf65602
bad-args cffd2e36811dfd7c46e7675f0faa5af1725858f1a7126142006e58dabdf65602
bad-dir cffd2e36811dfd7c46e7675f0faa5af1725858f1a7126142006e58dabdf65602
HASHES
