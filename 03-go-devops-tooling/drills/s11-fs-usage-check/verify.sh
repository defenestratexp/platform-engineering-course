#!/usr/bin/env bash
# Objective pass/fail for s11-fs-usage-check. No self-grading.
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
sample 0e7391d09f1ef0a50bb66d129cb24fd5155521191c8e26cc8f2bc1f6c7c6c89f
sample-file 0e7391d09f1ef0a50bb66d129cb24fd5155521191c8e26cc8f2bc1f6c7c6c89f
inodes 14b673ba4759523315da93f13d629eee9be9297741eb1a333d1e4cb02d45ff99
all-ok 9400e65bf24bfbb1089b47ca9ece05e40ec57906b0e3ac26548100c92bb89e4d
warn-only 577a6ddb475ee969552b9b07eae513308c6122dd4a77802f92c851d02ae1f077
edge 7b8008c5ab0c61047169225dcae85fa749a32dd41edc1c6aa10d57bccb94ab23
equal 64ec12045400c510af942e47831cfb0dd7d094c6f400005423ad94597cb42169
header-only 041a4128ca1558c94df55a800fce3635112bdd115dd28187bb5afe884d691115
missing-file 3a0c76880ab4ca1b2cffec5a3a199dd80a2ab3512c7f4c99f5aad2d0165beacb
bad-flag f1fec6f277a1a511a84aa8a3fbc1dd317a504bd181453375b0537446d97577d7
bad-number f1fec6f277a1a511a84aa8a3fbc1dd317a504bd181453375b0537446d97577d7
out-of-range f1fec6f277a1a511a84aa8a3fbc1dd317a504bd181453375b0537446d97577d7
inverted f1fec6f277a1a511a84aa8a3fbc1dd317a504bd181453375b0537446d97577d7
missing-value f1fec6f277a1a511a84aa8a3fbc1dd317a504bd181453375b0537446d97577d7
two-files f1fec6f277a1a511a84aa8a3fbc1dd317a504bd181453375b0537446d97577d7
big 8841e8e032e727bd52eedbdbb1a7f9c980d3ddadc0dd248b3ed0fc4e4f2983b7
HASHES
