#!/usr/bin/env bash
# Node network bootstrap, as the team wrote it. setup.sh runs this INSIDE the lab's
# "node" container (a privileged container with its own network namespace), never on
# your machine. It does by hand what a CNI plugin does for every pod:
#
#   cni0                 a Linux bridge, the pods' gateway, 10.244.1.1/24
#   pod-a, pod-b         one network namespace per "pod", each with an eth0
#   veth-a, veth-b       the host-side ends of each pod's veth pair, plugged into cni0
#   NAT                  pods reach the outside world through the node's address
set -euo pipefail

POD_CIDR=10.244.1.0/24
GATEWAY=10.244.1.1

# 1. The node forwards packets between interfaces.
sysctl -qw net.ipv4.ip_forward=0

# 2. The bridge.
ip link add cni0 type bridge
ip addr add "$GATEWAY/24" dev cni0
ip link set cni0 up

# 3. One namespace and one veth pair per pod.
for p in a b; do
    ip netns add "pod-$p"
    ip link add "veth-$p" type veth peer name eth0 netns "pod-$p"
    ip link set "veth-$p" master cni0
    ip -n "pod-$p" link set lo up
    ip -n "pod-$p" link set eth0 up
done
ip -n pod-a addr add 10.244.1.10/24 dev eth0
ip -n pod-b addr add 10.244.1.11/24 dev eth0

# 4. Host ends up, and the MTU the network team asked for on the new uplink.
ip link set veth-b up
ip link set veth-b mtu 1400

# 5. Default routes for the pods.
ip -n pod-a route add default via "$GATEWAY"

# 6. Masquerade pod traffic that leaves the node.
iptables -t nat -A POSTROUTING -s 10.244.2.0/24 ! -o cni0 -j MASQUERADE

echo "node bootstrap finished"
