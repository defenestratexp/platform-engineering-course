#!/usr/bin/env bash
# Builds the broken environment for e11-conntrack-full. Idempotent: resets to the broken state.
#
# WHAT THIS CHANGES ON THE DRILL HOST (read this):
#   The connection-tracking limit, net.netfilter.nf_conntrack_max, can only be set from
#   the host's initial network namespace (it is read-only inside containers, and inside
#   the k3d nodes), and it applies to every namespace on the box. Each namespace keeps
#   its own count, so the limit only bites a namespace whose own table outgrows it. This
#   drill lowers it to 4096 while it runs. Before lowering it, setup.sh checks that no
#   network namespace on the host has more than 2048 tracked connections, and aborts if
#   one does. The original value is saved in .state/ the first time and restored by
#   teardown.sh; a reboot also restores the default.
#
#   Everything else (the drill's traffic, its firewall rule, its conntrack table) lives in
#   the e11-edge container's own network namespace.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
require_cmd sudo
sudo true || unrunnable "this drill needs sudo on the drill host to lower nf_conntrack_max."
LOW=4096; C=e11-edge; IMG=course-drill/e11-edge:1.0
S="$DRILL_DIR/.state"; W="$DRILL_DIR/work"
mkdir -p "$S"
sysctl_max() { cat /proc/sys/net/netfilter/nf_conntrack_max 2>/dev/null; }
[ -n "$(sysctl_max)" ] || sudo modprobe nf_conntrack
cur=$(sysctl_max)
if [ ! -s "$S/nf_conntrack_max.orig" ]; then
    if [ "$cur" = "$LOW" ]; then cat /proc/sys/net/netfilter/nf_conntrack_buckets > "$S/nf_conntrack_max.orig"
    else echo "$cur" > "$S/nf_conntrack_max.orig"; fi
fi
info "nf_conntrack_max was $(cat "$S/nf_conntrack_max.orig") (saved in .state/)"

docker rm -f $C >/dev/null 2>&1 || true
docker build -q -t $IMG "$DRILL_DIR/image" >/dev/null
rm -rf "$W"; mkdir -p "$W"; cp "$DRILL_DIR/image/pool.conf" "$W/pool.conf"

# Safety: no namespace may be anywhere near the lowered limit.
worst=$(sudo sh -c 'for p in $(lsns -t net -n -o PID); do nsenter -t $p -n cat /proc/sys/net/netfilter/nf_conntrack_count 2>/dev/null; done' | sort -n | tail -n1)
[ "${worst:-0}" -lt $((LOW / 2)) ] || unrunnable "a network namespace on this host tracks ${worst} connections; lowering the limit to $LOW would hurt it. Not running."
sudo sysctl -qw net.netfilter.nf_conntrack_max=$LOW

docker run -d --name $C --hostname edge-01 --label course-drill=e11 --cap-add NET_ADMIN \
    --ulimit nofile=65536:65536 -v "$W:/etc/edge" $IMG >/dev/null
full() { [ "$(docker exec $C cat /proc/sys/net/netfilter/nf_conntrack_count 2>/dev/null || echo 0)" -ge $((LOW - 64)) ]; }
wait_for 90 full || info "(the table is filling slowly; give it a minute)"
sleep 8
echo
echo "Environment up: container $C (the box is 'edge-01'). The pool's config is $W/pool.conf (/etc/edge)."
echo "Checkout traffic so far:"; docker logs $C 2>&1 | grep checkout | tail -n 5 | sed 's/^/    /'
