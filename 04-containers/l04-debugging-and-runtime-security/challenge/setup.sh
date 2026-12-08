#!/usr/bin/env bash
# l04 setup: plants the incident. Builds course-m04-l04-ledger:1 and course-m04-l04-cache:1
# (distroless, no shell) with settings generated for this run, creates the network
# course-m04-l04-net, starts the cache, and starts the ledger the way production does today
# (work/run-ledger.sh). Copies starter/ to work/ unless it exists. The expected answers are
# stored only as salted hashes, in work/.incident.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
require_cmd python3
require_cmd sha256sum

P=course-m04-l04
docker rm -f "$P-ledger" "$P-cache" >/dev/null 2>&1 || true
docker network rm "$P-net" >/dev/null 2>&1 || true

# This run's incident.
cfg_port=$(( 20000 + RANDOM % 10000 ))
real_port=$(( 30000 + RANDOM % 10000 ))
journal="/tmp/.ledger-$(python3 -c 'import secrets; print(secrets.token_hex(4))').journal"
caps=(NET_ADMIN SYS_PTRACE SYS_RESOURCE)
cap=${caps[$((RANDOM % 3))]}
salt=$(python3 -c 'import secrets; print(secrets.token_hex(8))')

B=$(mktemp -d); trap 'rm -rf "$B"' EXIT
cp -R "$DRILL_DIR/images/ledger" "$DRILL_DIR/images/cache" "$B/"
printf '{"cache": "%s-cache:%d", "journal": "%s"}\n' "$P" "$cfg_port" "$journal" > "$B/ledger/ledger.json"
printf '{"port": %d}\n' "$real_port" > "$B/cache/cache.json"
for c in ledger cache; do
    echo "building $P-$c:1"
    docker build -q -t "$P-$c:1" "$B/$c" >/dev/null
done

docker network create "$P-net" >/dev/null
docker run -d --name "$P-cache" --network "$P-net" \
    --read-only --cap-drop ALL --security-opt no-new-privileges \
    "$P-cache:1" >/dev/null

if [ ! -d "$DRILL_DIR/work" ]; then
    cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
    sed -i "s/@EXTRA_CAP@/$cap/" "$DRILL_DIR/work/run-ledger.sh"
    echo "starter copied to work/."
else
    echo "work/ already exists; leaving your files alone (the incident below is new, though)."
fi

# Production's launch, as it was before anyone touched it.
sed "s/@EXTRA_CAP@/$cap/" "$DRILL_DIR/starter/run-ledger.sh" > "$B/incident.sh"
bash "$B/incident.sh" >/dev/null

h() { printf '%s' "$salt:$1:$2" | sha256sum | cut -d' ' -f1; }
{
    echo "salt=$salt"
    echo "journal_file=$(h journal_file "$journal")"
    echo "configured_cache=$(h configured_cache "$P-cache:$cfg_port")"
    echo "cache_listen_port=$(h cache_listen_port "$real_port")"
    echo "extra_capability=$(h extra_capability "$cap")"
} > "$DRILL_DIR/work/.incident"

sleep 2
echo
docker ps --filter "name=^$P-" --format 'table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}'
echo
echo "Ready. Read README.md. Try: curl -i http://127.0.0.1:18441/ready"
