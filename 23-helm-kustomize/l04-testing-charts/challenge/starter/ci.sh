#!/usr/bin/env bash
# CI gate for a Helm chart. Usage: ci.sh <chart directory>
# Exit 0 if the chart may be merged, non-zero if not.
set -euo pipefail
CHART=${1:?usage: ci.sh <chart directory>}

helm lint "$CHART"
