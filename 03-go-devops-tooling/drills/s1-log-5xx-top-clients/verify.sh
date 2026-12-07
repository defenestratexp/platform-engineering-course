#!/usr/bin/env bash
# Objective pass/fail for s1-log-5xx-top-clients. No self-grading.
#
# Runs solve.py (or solve.sh) against the hidden cases built by gen.py and
# compares the sha256 of its output with the hashes below. Only hashes live
# here, never expected output. Exit 2 if the stub has not been written.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 "$DRILL_DIR/../../../lib/scripting.py" "$DRILL_DIR" <<'HASHES'
sample-top5 51b961eab9c4432d2f5fac0499cc61a2e2e3bee9f0b1843284f57fb03558f036
empty 91a10ed143a93a65ad3c99a0453cc0ed638fdf3e41c319f23441ddbe35fbd815
only-malformed a23a6793208bc909825c4b1e4308ea225de3a3c2411d14032bb20b7def08ee2f
no-5xx 91a10ed143a93a65ad3c99a0453cc0ed638fdf3e41c319f23441ddbe35fbd815
ties f516db901d01d08efe342e92bac066adc4b0f26a9d826ae662d0bc517ec573df
n-zero 91a10ed143a93a65ad3c99a0453cc0ed638fdf3e41c319f23441ddbe35fbd815
n-larger 2bacd57923438b730b03609d9228634ca9a37f9256b86107bef258888af2b855
boundaries c6a1f674db2a8d8ff25a792d173d7a95d8e2810774566bc16365606e58de891a
big 14fb9f193d93536c64f7655571d9b24809858e080c127a751d93f5311414ca86
big-dense ab8d02bc3160f7bffe656eb57befad5e766c59d47441aea47ac8eaa84899fede
HASHES
