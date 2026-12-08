#!/usr/bin/env bash
# l10-https-server setup: copies the starter into work/ and rebuilds the lab database
# (course-m14-mysql) in the state this lesson starts from: stage 'sessions'.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"
require_docker

nb_copy_starter
"$NB_DB" up sessions

echo
echo "Ready. The app's DSN for this machine:  ../../lib-notebin/db dsn"
echo "Read README.md, then work in work/."
