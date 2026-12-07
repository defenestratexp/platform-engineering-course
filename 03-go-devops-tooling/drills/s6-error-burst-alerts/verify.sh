#!/usr/bin/env bash
# Objective pass/fail for s6-error-burst-alerts. No self-grading.
#
# Runs solve.py against the hidden cases built by gen.py and compares the sha256
# of its output with the hashes below. Only hashes live here, never expected
# output. Exit 2 if the stub has not been written.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 "$DRILL_DIR/../../../lib/scripting.py" "$DRILL_DIR" <<'HASHES'
sample fed7f60c7628824e2f1bb030e3531e90190921ebb042f765b87e1f0554fe04fd
empty 5e294071966896b571c2f4c9023c88d27258d074194407bb786b8e4726ebe22e
only-junk ead5b37e4b7e008d8a49bac51b1b0c1e2a0e8678e377de67e78ba96053b60e53
k-one dd2a8d9b77c4886d9e2d2fc2b5bd79d8eba1d7612f8af17e638012c984f9a57c
edge 594de6294b024ddd3fce710ffb2d02d19f521058db1ed59a048a7fe99760684f
reclear a845f48138f52a45130e3b8369bcbb0a80b9d3a59f365132aeed569197574156
medium 7d7932d93a6c89a4a55079967318a8fea32cf9b08badc48f044643daf96219e0
big 543d436d9e8425d96ae60f906af1a65cbdf4a0f8ff805bc910362216bb8bf25c
big-tight f2cae25f2372d9c0b1892f6fd0e3a1a2591a52947a046f17ce71f83a843b4837
HASHES
