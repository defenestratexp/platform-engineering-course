#!/usr/bin/env bash
# Builds the broken environment for e5-silent-segfault. Idempotent: resets to the broken state.
#
# Runs on the drill host as your user, in this directory only. Nothing is installed,
# and no system setting is changed: core dumps are enabled only inside the job wrapper
# (ulimit -c in bin/month-end-close), and where cores go is whatever the host's
# kernel.core_pattern already says.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd gcc
require_cmd gdb

B="$DRILL_DIR/build"; W="$DRILL_DIR/work"
rm -rf "$B" "$W"; mkdir -p "$B" "$W/bin" "$W/out"
gcc -g -O0 -shared -fPIC -Wl,-soname,libcsvx.so.1 -o "$B/libcsvx.so.1" "$DRILL_DIR/src/csvx.c"
gcc -g -O0 -o "$W/bin/ledgerstat" "$DRILL_DIR/src/ledgerstat.c" -I"$DRILL_DIR/src" \
    "$B/libcsvx.so.1" -Wl,-rpath,'$ORIGIN/../lib'
mkdir -p "$W/lib"; cp "$B/libcsvx.so.1" "$W/lib/"
cp "$DRILL_DIR/data/ledger-2026-11.csv" "$W/ledger-2026-11.csv"

cat > "$W/bin/month-end-close" <<'SH'
#!/bin/sh
# Month-end close, step 3 of 5: ledger summary. Called by the scheduler.
cd "$(dirname "$0")/.." || exit 1
ulimit -c unlimited
exec >>out/job.log 2>&1
./bin/ledgerstat ledger-2026-11.csv > out/report.txt
echo "$(date -Is) month-end-close step 3: ledgerstat exited $?"
SH
chmod +x "$W/bin/month-end-close"
"$W/bin/month-end-close" || true

echo
echo "Environment up in $W"
echo "The scheduler just ran: $W/bin/month-end-close"
