#!/usr/bin/env bash
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
rm -rf "$DRILL_DIR/build" "$DRILL_DIR/work"
# Cores of this drill's binary, if the host hands cores to apport (Ubuntu default).
if ls /var/lib/apport/coredump/ 2>/dev/null | grep -q 'ledgerstat'; then
    sudo -n find /var/lib/apport/coredump -name '*ledgerstat*' -delete 2>/dev/null \
        || echo "Cores left in /var/lib/apport/coredump (root-owned dir): sudo rm /var/lib/apport/coredump/*ledgerstat*"
fi
rm -f "$DRILL_DIR"/core "$DRILL_DIR"/core.* "$DRILL_DIR"/work/core* 2>/dev/null || true
echo "e5 removed. evidence.txt and MY-NOTES.md are yours and were left in place."
