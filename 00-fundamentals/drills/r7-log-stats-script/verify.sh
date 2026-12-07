#!/usr/bin/env bash
# Objective pass/fail for r7-log-stats-script. No self-grading.
#
# Runs solve.py against the hidden repos built by gen.py and compares the sha256 of its
# output with the hashes below. Only hashes live here, never expected output. Exit 2 if
# the stub has not been written.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
require_cmd git
python3 "$DRILL_DIR/../../../lib/scripting.py" "$DRILL_DIR" <<'HASHES'
sample 7cfbfbdd61526f3320d8f52c46e39a4c0b5de776bdbdbc0b20f0050cb4c5773a
single 4fb28bbe4c46c95aad3f5312fedacdb4134a199b4fc259e65c130637537ec6aa
awkward ef047eeb458eacb65d5fb9a6e7f14277c19d37b2b75c45c5b83c197825eccd59
unicode 1822d26fabbcc99ab6d4dc6ab7d332ea41b52023cac0946c307267a440107dfa
mailmap 909b5253d22cad3c529f34b1601dfce943d3be384eb8c689806cdf01e00a0f7e
ties 460c421e79d2ea093e8cfd791af05d899b4ba93ff56e3c58a59d1d031c7a69f7
merges afc42988a1bad8a72d1b8645230c893d08445d077382c44fc28b6c2bd59d96ac
big 9bb60970bf7cbcd0b89e95c8311796d68ff7a084209aa954ceb439f9f7722c2a
HASHES
