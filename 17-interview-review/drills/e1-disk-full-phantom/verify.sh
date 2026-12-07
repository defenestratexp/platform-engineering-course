#!/usr/bin/env bash
# Objective pass/fail for e1-disk-full-phantom. No self-grading.
# TO AUTHOR: assert the SYMPTOM IS GONE, not that a particular edit was made -
# any viable fix must pass. Exit 0 = PASS, non-zero = FAIL.
set -uo pipefail
fail() { echo "FAIL: $*"; exit 1; }

echo "verify.sh for e1-disk-full-phantom is not implemented yet."
echo "See AUTHORING.md at the repo root."
exit 2
