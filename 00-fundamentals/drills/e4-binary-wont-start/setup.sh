#!/usr/bin/env bash
# Builds the broken environment for e4-binary-wont-start. Idempotent: resets to the broken state.
#
# Everything happens inside one container (e4-ledger-host, debian:12-slim) that plays the
# part of a long-lived production box. Nothing is installed on the drill host.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
require_cmd gcc

C=e4-ledger-host
B="$DRILL_DIR/build"
rm -rf "$B" "$DRILL_DIR/.state"; mkdir -p "$B" "$DRILL_DIR/.state"

# Last year's release, installed system-wide, and this release from the vendor tarball.
gcc -shared -fPIC -O2 -DLIBINV_VERSION='"1.4.0"' -Wl,-soname,libinv.so.1 \
    -Wl,--version-script="$DRILL_DIR/src/libinv-1.map" -o "$B/libinv.so.1.4.0" "$DRILL_DIR/src/libinv.c"
gcc -shared -fPIC -O2 -DLIBINV_V2 -DLIBINV_VERSION='"2.1.0"' -Wl,-soname,libinv.so.2 \
    -Wl,--version-script="$DRILL_DIR/src/libinv-2.map" -o "$B/libinv.so.2.1.0" "$DRILL_DIR/src/libinv.c"
ln -sf libinv.so.2.1.0 "$B/libinv.so.2"
gcc -O2 -o "$B/invctl" "$DRILL_DIR/src/invctl.c" -L"$B" -l:libinv.so.2
rm -f "$B/libinv.so.2"

cat > "$B/nightly-reconcile" <<'SH'
#!/bin/sh
# Installed by the platform team. Run from cron at 02:10 as root.
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
exec /opt/invctl/bin/invctl reconcile
SH
chmod +x "$B/nightly-reconcile"

docker rm -f "$C" >/dev/null 2>&1 || true
docker run -d --name "$C" --hostname ledger-01 --label course-drill=e4 debian:12-slim sleep infinity >/dev/null
docker exec "$C" mkdir -p /opt/invctl/bin /opt/invctl/lib
docker cp "$B/libinv.so.1.4.0" "$C:/usr/local/lib/libinv.so.1.4.0"
docker cp "$B/libinv.so.2.1.0" "$C:/opt/invctl/lib/libinv.so.2.1.0"
docker cp "$B/invctl" "$C:/opt/invctl/bin/invctl"
docker cp "$B/nightly-reconcile" "$C:/usr/local/bin/nightly-reconcile"
docker exec "$C" sh -c 'ln -sf libinv.so.1.4.0 /usr/local/lib/libinv.so.1 && ldconfig'
docker exec "$C" sh -c 'cat > /opt/invctl/INSTALL.txt <<TXT
invctl 2.1 - install notes
  1. Unpack to /opt/invctl.
  2. Run the nightly job.
TXT'
docker inspect -f '{{.Id}}' "$C" > "$DRILL_DIR/.state/container-id"
rm -rf "$B"

echo
echo "Environment up: container $C (the box is 'ledger-01')."
echo "Get a shell on it with:  docker exec -it $C bash"
