#!/usr/bin/env bash
# Removes the drill and RESTORES the host's nf_conntrack_max to the value saved by setup.sh.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
S="$DRILL_DIR/.state"
docker rm -f e11-edge >/dev/null 2>&1 || true
if [ -s "$S/nf_conntrack_max.orig" ]; then
    orig=$(cat "$S/nf_conntrack_max.orig")
    sudo sysctl -qw net.netfilter.nf_conntrack_max="$orig"
    echo "nf_conntrack_max restored to $orig."
fi
rm -rf "$S" "$DRILL_DIR/work"
docker image rm course-drill/e11-edge:1.0 >/dev/null 2>&1 || true
echo "e11 removed."
