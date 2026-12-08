#!/usr/bin/env bash
# l18-deploy-k3d setup: copies the starter into work/ and rebuilds the lab database
# (course-m14-mysql) in the state this lesson starts from: stage 'users'.
# Also writes a self-signed localhost certificate to work/assets/tls/.
# Creates namespace m14-l18 and a Service there that points at the lab database.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"
require_docker
require_kube

nb_copy_starter
"$NB_DB" up users
nb_make_tls "$NB_WORK/assets/tls"
require_cmd k3d

NS=m14-l18
kc get namespace "$NS" >/dev/null 2>&1 || kc create namespace "$NS"
"$NB_DB" k3d "$NS"

echo
echo "Ready. The app's DSN for this machine:  ../../lib-notebin/db dsn"
echo "Read README.md, then work in work/."
