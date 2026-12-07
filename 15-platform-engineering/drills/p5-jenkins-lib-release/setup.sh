#!/usr/bin/env bash
# Creates the starting library for p5-jenkins-lib-release: a git repo holding the v1
# shared library (starter/), with one commit and no tags. Never overwrites an existing repo,
# so re-running it can't destroy your work. Set JENKINS_LIB_DIR to use a different location.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd git
LIB=${JENKINS_LIB_DIR:-$DRILL_DIR/work/jenkins-shared-lib}
if [ -d "$LIB/.git" ]; then
    echo "Library already exists at $LIB; leaving it alone."
    exit 0
fi
mkdir -p "$LIB"
cp -a "$DRILL_DIR/starter/." "$LIB/"
git -C "$LIB" init -q -b main
git -C "$LIB" add -A
git -C "$LIB" -c user.name=platform -c user.email=platform@example.com commit -qm "jenkins-shared-lib: ntfy notification steps"
echo
echo "Library ready: cd $LIB"
echo "The task is in README.md."
