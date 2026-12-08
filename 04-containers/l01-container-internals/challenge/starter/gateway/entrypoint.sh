#!/bin/sh
# Prepares the routing table from $ROUTES, then starts the gateway.
set -e
mkdir -p /tmp/gateway
echo "$ROUTES" | tr ',' '\n' | awk -F= 'NF==2 {printf "%s %s\n", $1, $2}' > /tmp/gateway/routes
echo "entrypoint: $(wc -l < /tmp/gateway/routes) routes prepared"
python /app/gateway.py
