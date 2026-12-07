#!/bin/sh
# edge-01: the rates service, the session pool that fronts it, and checkout traffic.
# Host firewall policy (applied on every edge box): drop packets conntrack calls INVALID.
iptables -C INPUT -m conntrack --ctstate INVALID -j DROP 2>/dev/null \
    || iptables -A INPUT -m conntrack --ctstate INVALID -j DROP
python3 -u /srv/rates.py &
sleep 1
python3 -u /srv/pool.py &
python3 -u /srv/checkout.py &
wait
