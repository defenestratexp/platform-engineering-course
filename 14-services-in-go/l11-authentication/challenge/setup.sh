#!/usr/bin/env bash
# l11-authentication setup: copies the starter into work/ and rebuilds the lab database
# (course-m14-mysql) in the state this lesson starts from: stage 'sessions'.
# Also writes a self-signed localhost certificate to work/assets/tls/.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"
require_docker

nb_copy_starter
"$NB_DB" up sessions
nb_make_tls "$NB_WORK/assets/tls"

echo
echo "Ready. The app's DSN for this machine:  ../../lib-notebin/db dsn"
echo "Read README.md, then work in work/."
