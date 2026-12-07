#!/usr/bin/env bash
# Objective pass/fail for p8-adoption-report. No self-grading.
#
# Runs solve.py against the hidden audit-log sets built by gen.py and compares the sha256 of
# its output with the hashes below. Only hashes live here, never expected output.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 "$DRILL_DIR/../../../lib/scripting.py" "$DRILL_DIR" <<'HASHES'
basic bc65fb4325f2844b2ca85449f32bdacd7433d0498aab011ba0e2364dd1079ca3
window d660c8e0967640bfefe6e0045be6170117164c32658b8f5ed5f2ecc811660149
versions 9a6d0dcc305770005a8e0440489876623649b2fb5514c63d1aa46715909ed95e
dupes-malformed 888b25c99c45549fa55b396493aff5678399b5b7952ad37746de6432579cf548
unknown 85ae60df7203e37ee96f2c9570d2cdc30488ba9f2aa3a260de42f10a9f7f9ca3
ties 1de51fe6deaadb8603855e9b90a65efba22c05dab574a82e5b47098cbffe43f5
big 758936a4b0d2901e07df9362b4d16f4990a34cd03a82a55bb81765141b529af1
HASHES
