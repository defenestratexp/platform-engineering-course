#!/usr/bin/env bash
# usage: restore.sh <backup-dir> <target-namespace>
# Rebuilds the application from <backup-dir> into <target-namespace> (creating it if
# needed). Safe to run twice.
set -euo pipefail
DIR=${1:?usage: restore.sh <backup-dir> <target-namespace>}
NS=${2:?usage: restore.sh <backup-dir> <target-namespace>}
k() { kubectl --context "${KUBE_CONTEXT:-k3d-practice}" "$@"; }

echo "restore.sh: not written yet" >&2
exit 1
