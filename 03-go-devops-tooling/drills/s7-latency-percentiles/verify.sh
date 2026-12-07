#!/usr/bin/env bash
# Objective pass/fail for s7-latency-percentiles. No self-grading.
#
# Runs solve.py against the hidden cases built by gen.py and compares the sha256
# of its output with the hashes below. Only hashes live here, never expected
# output. Exit 2 if the stub has not been written.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 "$DRILL_DIR/../../../lib/scripting.py" "$DRILL_DIR" <<'HASHES'
sample 26e9b6c1d94a6a465d3ad9757c14f28b5b695852ebe33360ca70d21bafcc4456
tiny afef0879e9d0c928cdb1b783b1bd7f21038445d259521ce6521bb723bdd585eb
empty 2da02bf3345db12e70918db3a470c7078b7a9679b193fa463a292978b8eeb0d0
all-junk c0ad4d66e97bd797d8f41dea0eda804321737be9de048ccc3632b145626a4aa7
edge ec5d61d4191fcac624f3a4e011a3370d3c6a8a6d85ea50ede6023ba817c57ab5
medium 1ceb7be1303e903448deca850afc72b9859739cd2e4fac0321223af81dc91f8b
big 558fdf0d226be008e2e26b90a3e5e853c9405af65fe65d315875956b011ed2e7
HASHES
