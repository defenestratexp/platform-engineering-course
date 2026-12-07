#!/usr/bin/env bash
# Objective pass/fail for s9-config-diff. No self-grading.
#
# Runs solve.py against the hidden cases built by gen.py and compares the sha256
# of its output with the hashes below. Only hashes live here, never expected
# output. Exit 2 if the stub has not been written.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 "$DRILL_DIR/../../../lib/scripting.py" "$DRILL_DIR" <<'HASHES'
sample 872beaa7cbdcf981ff58041209ccd77fb186cea4ac49a9853348e8046f732512
identical ed52ce7e44d10f57ae61831f97f3d54d5add7225da7beab64eff81537d4ff181
empty ed52ce7e44d10f57ae61831f97f3d54d5add7225da7beab64eff81537d4ff181
from-empty 2623c79d2ab7dd96a042174897f7ade7a555b771b43f99136ca689a40464b49b
edge b6b6c5b774d8a124b5383a155e64485300cfd3fe1fb67a95ef62e8719978278f
bad-json 5f8bd21203fdbe78b3339b6c8102f5a67cea53316e7b8797aa7aea63e498d985
not-object 5f8bd21203fdbe78b3339b6c8102f5a67cea53316e7b8797aa7aea63e498d985
random 19cd89d7ffaa156116bdc6fe6fa6c40c8e114a7de7cc4572ffd5afe6c9369cf7
big 39565e9c49c3a5f078d11fdab59fc7734f64566f22244a40adf02f98defb222a
HASHES
