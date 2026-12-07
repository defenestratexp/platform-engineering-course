#!/bin/sh
# Prints: fake <tool> <version> pwd=<dir> args=[a] [b c] ... ; exits 7 if the first arg is "fail".
tool=$(basename "$0")
out="fake $tool $FAKE_VERSION pwd=$(pwd) args="
for a in "$@"; do out="$out[$a] "; done
echo "$out"
[ "${1:-}" = fail ] && exit 7
exit 0
