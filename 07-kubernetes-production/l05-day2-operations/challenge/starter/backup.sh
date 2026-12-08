#!/usr/bin/env bash
# usage: backup.sh <namespace> <backup-dir>
# Writes everything needed to rebuild the namespace's application into <backup-dir>,
# including the contents of its volumes. Must not need the source namespace to restore.
set -euo pipefail
NS=${1:?usage: backup.sh <namespace> <backup-dir>}
DIR=${2:?usage: backup.sh <namespace> <backup-dir>}
k() { kubectl --context "${KUBE_CONTEXT:-k3d-practice}" "$@"; }
mkdir -p "$DIR"

echo "backup.sh: not written yet" >&2
exit 1
