#!/usr/bin/env bash
# CI quality gate for a Terraform repository. See ../README.md for the contract.
#
# Usage: ci.sh [repo-dir]      (default: the repo/ directory next to this script)
set -uo pipefail

REPO="${1:-$(cd "$(dirname "$0")" && pwd)/repo}"

echo "ci.sh: not implemented yet" >&2
exit 2
