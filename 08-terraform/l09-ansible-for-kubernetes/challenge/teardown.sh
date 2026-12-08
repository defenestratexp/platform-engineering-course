#!/usr/bin/env bash
# l09 teardown: deletes the lesson's namespaces and work/. Keeps the pinned toolchain
# in .cache/ for next time; pass --all to remove that too.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
if command -v kubectl >/dev/null 2>&1 && kc get --raw /readyz >/dev/null 2>&1; then
    kc delete namespace m08-l09-dev m08-l09-prod m08-l09-try --ignore-not-found --wait=true --timeout=120s
else
    echo "cluster '$DRILL_KUBE_CONTEXT' not reachable; namespaces m08-l09-* not deleted." >&2
fi
rm -rf "$DRILL_DIR/work"
echo "work/ removed."
if [ "${1:-}" = "--all" ]; then
    rm -rf "$DRILL_DIR/.cache"
    echo ".cache/ removed."
fi
