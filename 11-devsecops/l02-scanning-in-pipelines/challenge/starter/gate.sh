#!/usr/bin/env bash
# gate.sh <repo-dir>: the security gate for a pull request.
#
#   exit 0  the repository may merge
#   exit 1  it may not; every reason is printed
#   anything else non-zero: the gate could not do its job (and so must not pass)
#
# Contract: see ../README.md. Start by deciding what "could not do its job" looks like.
set -uo pipefail

echo "gate.sh: not written yet" >&2
exit 2
