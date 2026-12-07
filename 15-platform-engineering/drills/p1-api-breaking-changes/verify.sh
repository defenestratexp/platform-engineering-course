#!/usr/bin/env bash
# Objective pass/fail for p1-api-breaking-changes. No self-grading.
#
# Runs solve.py against the hidden spec pairs built by gen.py and compares the sha256 of
# its stdout plus its exit code with the hashes below. Only hashes live here, never
# expected output. Exit 2 if the stub has not been written.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 "$DRILL_DIR/../../../lib/scripting.py" "$DRILL_DIR" <<'HASHES'
same e218425febd380cae1870c23423a248fe84e784e878432d62e60b25995db13c9
docs e2e1e25681097ecf6ec55d44736cfe69146075b0cb243accb456dfca6a924bd1
additive 39d5a0f872517a3352528b9e0aac9e7421fcefabff14e5c367012481dbbbf645
enum-ref 8ce308442b340a98fa9daebce57699c60320c67f06a14cee860b836f14b0dd8b
required cd2ca8c94e371ac3c705f4a2f2227195c0fac6719e5bec1cf91dc10d88fd1360
removed 49640c17320de39d3b28fe875b0ce70b989b011ea94bd4288c52f9baa5038821
type-change b2d97be796debdeeeb11fa847d79e254e15f4437d1f6e15076b9340452ae21ec
zero e9346d7a508d6ceb0b0bfcc0b796b3776e7c77dd3810b20ccc1cdc6ba26fa0fe
deprecate 6a1d079dfe2db813b29bb45dde6f6b000151162e202c9f6218acfac2c149c02f
chained-ref 4388dda2d93b6248f78d285af89330396461a593c2abfea139d63baf72a7cbf3
HASHES
