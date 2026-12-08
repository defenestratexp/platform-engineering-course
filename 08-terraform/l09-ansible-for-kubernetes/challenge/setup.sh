#!/usr/bin/env bash
# l09 setup: makes sure ansible-core and kubernetes.core are available (installing a
# pinned copy into .cache/ if they aren't), copies the playbook into work/, writes a
# vault password file for you, and removes any namespaces left from an earlier run.
# The playbook itself creates the m08-l09-dev and m08-l09-prod namespaces.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/tools.sh"
require_kube
need_ansible install
WORK="$DRILL_DIR/work"
if [ -e "$WORK" ]; then
    echo "work/ already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
mkdir -p "$WORK"
cp -R "$DRILL_DIR/starter/." "$WORK/"
# A random vault password, readable only by you. In a real repo this file is never
# committed; CI gets the password from its secret store.
( umask 077; od -An -N24 -tx1 /dev/urandom | tr -d ' \n' >"$WORK/.vault-pass"; echo >>"$WORK/.vault-pass" )
kc delete namespace m08-l09-dev m08-l09-prod --ignore-not-found --wait=true --timeout=120s >/dev/null
echo "Ready. ansible: $(command -v ansible-playbook) (${ANSIBLE_SOURCE})"
if [ "$ANSIBLE_SOURCE" = cache ]; then
    echo "Put the pinned toolchain in your shell with:  eval \"\$(./tools.sh)\""
fi
echo "Then: cd work && ansible-playbook -i inventories/dev site.yml"
