#!/usr/bin/env bash
# Objective pass/fail for s5-retry-decorators. No self-grading.
#
# Runs solve.py (your decorators + the given driver.py) against the hidden cases and compares the sha256
# of its output with the hashes below. Only hashes live here, never expected
# output. Exit 2 if the stub has not been written.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 "$DRILL_DIR/../../../lib/scripting.py" "$DRILL_DIR" <<'HASHES'
sample fa02296c72feb0f9a789c886158f74ab0b6fba8bc43311f22e732e4195b8d56a
retry-basics f853153dc28dda48396976516a8f2819c67b61dec04c2ec696a7434b1d086b09
retry-fatal c6199a3e0cdf8168801e166cc714b4d35733ed40dae12e30514955d7a5e4797d
retry-backoff dcc1710929392d92cc02cf67e738c7c8305f30192dba8b948d199bdfccd34769
retry-bad 43b09350c54bc8dbf6531330e874afe5bbe941aa0d2d2eb60fcad0efe46cfc23
wraps 41bea478ac2703102c0dc701d5086a65c428d02a5e5e3537301e9c233e54ef01
memo-keys fc25e868d69f9c1e06726e0864e20d6544990babcbe29d873dff899348bc0dd5
sweep ce767fc1c0387181e6142115624040475897a3ab02bc2a36ef784170c83510a8
random ef807e93102a12a0104574eaf410e53f891de00d8288bb8ad1a5aaae73016e9f
HASHES
