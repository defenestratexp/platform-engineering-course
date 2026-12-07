#!/usr/bin/env bash
# Objective pass/fail for s8-rate-limiter. No self-grading.
#
# Runs solve.py (your class + the given driver.py) against the hidden cases built by gen.py and compares the sha256
# of its output with the hashes below. Only hashes live here, never expected
# output. Exit 2 if the stub has not been written.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 "$DRILL_DIR/../../../lib/scripting.py" "$DRILL_DIR" <<'HASHES'
sample 1beb0d4bf9d5bba5e0a3224d89a628158f607897a15c899eda62d81e4840fe93
burst a13566afea45768f65b2c1549460e99e0b8cbd23b4bc69fb88f3a7d9df4fbecf
refill eab729421d2c4f1c1517e4aef1d9c358c093f2557e3ea8016185af7cb2faaa5e
slow-rate c369ddcbc555cd83badb8a22953c7f71cf1f17bbb191a32fca0afa2c569f1e64
keys e9193928d2f37d6524d4939346e5f4b81414ddad0f8f450f3d6743572f4ce684
cost 16c8a3fc2dd3eab798ed4c27c8c24d62eb90958837687f150284b21836e93180
remaining-free fce0e2c42bb590853385f89db34c406d83e5373347a6fab0e582c5a60bf1e033
validation 817dbe9e2f885a4492434bbbb8d66c3b5e5fce93b7b3dd9cb337599436534022
random cef93910074ab23090e0589d36f76567575a8d2db5636931a1e2756929724995
HASHES
