#!/bin/sh
# Applies the host firewall from /etc/firewall/rules.v4, then starts the service.
# A rules file that does not load stops the container: fail closed, never open.
set -e
iptables-restore < /etc/firewall/rules.v4
echo "firewall: loaded /etc/firewall/rules.v4"
exec python3 -u /srv/server.py
