#!/usr/bin/env bash
# Stand-in for the linter. Fails when LINT_FAILS=1.
touch "${STAGE_MARKS:-.}/lint.ran"
if [ "${LINT_FAILS:-0}" = 1 ]; then
    echo "src/ledger.py:42: E999 SyntaxError: invalid syntax" >&2
    exit 1
fi
echo "lint clean"
