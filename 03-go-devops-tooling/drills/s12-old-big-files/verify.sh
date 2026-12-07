#!/usr/bin/env bash
# Objective pass/fail for s12-old-big-files. No self-grading.
#
# Runs solve.sh against the hidden cases built by gen.py and compares the sha256
# of its output with the hashes below. Only hashes live here, never expected
# output. Exit 2 if the stub has not been written.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
require_cmd bash
require_cmd find
python3 "$DRILL_DIR/../../../lib/scripting.py" "$DRILL_DIR" <<'HASHES'
sample 61e94f38e7dac7a2674e856acf9eff547169b9ee75e56c3e12c1d6bfdcca5513
sample-all 3d6d3e7af0aeebf34eca504ea89065011d27053d5e2ca0d90fcee79421070eab
sample-bytes 61e94f38e7dac7a2674e856acf9eff547169b9ee75e56c3e12c1d6bfdcca5513
sample-gig a21e352fdbdbaa80a74409c7e52af9850b76c0f48efaa00ca7bc7e20f84568b2
none d5eb03ff248f0723eb9a56a8d286a28244a854b3b60acf8c25909e8932363e7f
edge 30379d41c7e09dc486c3db5250bc1fc68444ee77db439d3d95190b31651b3d67
random 1efcafa13592c92c27a86ab2687c26f4284fd66ffbb5c97206de982a466454c1
random-k 9a5debdc24ffac96f12c126dea0592ed2ec820d989f9dd35ef194497e6fb6033
bad-count 5f8bd21203fdbe78b3339b6c8102f5a67cea53316e7b8797aa7aea63e498d985
bad-days 5f8bd21203fdbe78b3339b6c8102f5a67cea53316e7b8797aa7aea63e498d985
bad-size 5f8bd21203fdbe78b3339b6c8102f5a67cea53316e7b8797aa7aea63e498d985
bad-dir 5f8bd21203fdbe78b3339b6c8102f5a67cea53316e7b8797aa7aea63e498d985
HASHES
