#!/usr/bin/env bash
# Builds the broken environment for k2-lb-healthcheck-firewall. Idempotent: resets the
# firewall rules and LB config to the state right after the hardening change, builds the
# backend image (alpine + python3 + iptables; the first run needs the package mirror),
# and starts everything.
#
#   firewall/rules.v4  the backends' host firewall, loaded at container start (edit this)
#   lb/haproxy.cfg     the load balancer config
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_compose
cd "$DRILL_DIR"
docker compose down --remove-orphans >/dev/null 2>&1 || true
cp firewall/rules.v4.template firewall/rules.v4
cp lb/haproxy.cfg.template lb/haproxy.cfg

# Can this host run iptables inside a container at all? If not, the drill is unrunnable.
docker compose --progress quiet build web1
docker run --rm --cap-add NET_ADMIN --entrypoint iptables drill-k2-backend:local -S INPUT >/dev/null 2>&1 \
    || unrunnable "iptables does not work inside containers on this host (needs NET_ADMIN and the netfilter modules)."

docker compose --progress quiet up -d --wait
echo
echo "catalog-web is behind the load balancer on 127.0.0.1:9446 (stats on 127.0.0.1:9447/stats)."
echo "The report is in README.md."
