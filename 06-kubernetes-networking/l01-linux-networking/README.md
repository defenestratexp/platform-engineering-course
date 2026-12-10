# l01 Linux networking under containers

By the end you can build a pod's network by hand (a namespace, a veth pair, a bridge, a
route and a NAT rule), say which netfilter hooks a packet passes on its way through a node,
and find the one missing piece when a pod can't reach something.

## Why it matters on a platform team

Every Kubernetes networking feature is built from a handful of Linux parts. A CNI plugin
creates namespaces, veth pairs, bridges and routes. kube-proxy writes NAT rules. NetworkPolicy
becomes packet filter rules or eBPF programs. When a pod "has no network", the cause is almost
always one of those parts in the wrong state, and you can only see it with Linux tools on the
node. People who know the parts debug in minutes; people who don't restart pods and hope.

## Concepts

### Network namespaces

A **network namespace** is a complete, separate copy of the kernel's network stack: its own
interfaces, addresses, routing table, packet filter rules, connection-tracking table and
`localhost`. A process sees only the stack of the namespace it is in.

Every pod gets one. All containers in a pod share it, which is why they can talk over
`localhost` and why two containers in one pod can't both listen on port 8080. A small
"pause" (sandbox) container holds the namespace open, so the app containers can restart
without the pod losing its IP.

`ip netns add NAME` creates a named namespace (a file under `/run/netns/`), and
`ip netns exec NAME CMD` runs a command inside it. Container runtimes usually don't name their
namespaces this way; you get into theirs with `nsenter -t <pid> -n` instead.

### veth pairs: a virtual cable

A new namespace only has a loopback interface, and it is down. To connect it to anything you
need a **veth pair**: two virtual interfaces joined back to back. A frame sent into one end
comes out of the other. You create the pair, then move one end into the pod's namespace and
call it `eth0`; the other end stays on the node.

```
   pod namespace           node (root namespace)
 +---------------+
 |  eth0         |<====== veth pair ======> vethXXXX  (node side)
 |  10.244.1.10  |
 +---------------+
```

`ip link` shows the pairing: a pod's `eth0@if7` means "my peer is interface index 7 in some
other namespace". On the node, `ip link` lists `vethXXXX@if2` (the pod's `eth0` is usually
index 2 inside its namespace). Both ends must be **up** for anything to pass. If the node side
is down, the pod side reports `NO-CARRIER` and its state shows `LOWERLAYERDOWN`.

### Bridges: a switch inside the node

A **Linux bridge** is a software layer-2 switch. You "plug" interfaces into it
(`ip link set vethXXXX master cni0`) and it forwards Ethernet frames between them by MAC
address, learning which MAC lives behind which port (`bridge fdb show`). Give the bridge
itself an IP address in the pod subnet and it doubles as the pods' **default gateway**: the
node's routing code takes over any packet sent to it.

So pod-to-pod traffic on one node never touches the routing table: pod-a ARPs for pod-b's
address, the bridge forwards the frames, done. Traffic leaving the node goes pod → bridge
(gateway) → the node's routing table → out of the node's uplink.

### Routing tables

A route says "to reach this prefix, send out this interface, optionally via this next hop".
`ip route` lists them. The kernel picks the **most specific matching prefix** (longest
prefix match); metrics only break ties between equally specific routes. `ip route get
ADDRESS` asks the kernel which route it would use, which is the fastest way to check your
reading of the table.

A pod normally has two routes: the connected subnet (`10.244.1.0/24 dev eth0`, added
automatically when you assign the address) and `default via 10.244.1.1`. Without the default
route, the pod can reach its neighbours but anything else fails at once with
`Network is unreachable`. That error comes from the pod's own kernel; no packet was sent.

The node has to **forward** packets between interfaces, which Linux refuses by default.
`net.ipv4.ip_forward=1` turns it on (per namespace). With it off, packets from pods reach the
node and silently go nowhere.

### Netfilter hooks and chains

**Netfilter** is the kernel framework that lets code inspect and change packets at five
points (hooks) on their way through the stack. `iptables` and `nftables` are two front ends
for writing the rules attached there. The iptables names for the hooks are the built-in
chains:

```
            packet arrives                                   packet leaves
                 |                                                ^
            PREROUTING --> routing --> FORWARD -----------> POSTROUTING
                              |                                   ^
                            INPUT --> local process --> OUTPUT ---+
```

- **PREROUTING**: every packet that arrives, before the routing decision. Destination NAT
  (DNAT) happens here, so routing sees the new destination.
- **INPUT**: packets for this host's own sockets.
- **FORWARD**: packets passing through (pod traffic leaving the node, or crossing between
  pods when the bridge hands frames to iptables).
- **OUTPUT**: packets created by local processes.
- **POSTROUTING**: every packet about to leave, after routing. Source NAT (SNAT and
  MASQUERADE) happens here.

Rules are grouped in **tables** by purpose: `filter` (accept or drop), `nat` (rewrite
addresses), `mangle` (change other header fields) and `raw` (before connection tracking).
Within a hook the tables run in a fixed order: raw, mangle, nat, filter. A rule is a match
plus a target; `ACCEPT`, `DROP` and `REJECT` end the evaluation, a jump to a user-defined
chain is like a function call, and a chain that runs out of rules falls back to its policy.

Read the rules with `iptables -t nat -S` (the same syntax you would type) or
`iptables -t nat -L -n -v` (with packet counters, which tell you whether a rule ever matched).
Modern distributions ship `iptables-nft`, which writes nftables rules underneath;
`nft list ruleset` shows the same rules in nftables form. Don't mix `iptables-legacy` and
`iptables-nft` on one host: you get two rule sets that can't see each other.

> **Bridged traffic and iptables.** With the `br_netfilter` kernel module loaded (Docker and
> Kubernetes load it) and `net.bridge.bridge-nf-call-iptables=1`, frames crossing a bridge
> also pass the iptables hooks. Kubernetes needs that so Service NAT works for pod-to-pod
> traffic on the same node. The side effect: a NAT rule that matches too broadly also
> rewrites pod-to-pod traffic.

### NAT and MASQUERADE

Pod addresses are usually private to the cluster. A server outside has no route back to
`10.244.1.10`, so a reply would go nowhere. The node fixes that with **source NAT**: on the
way out, rewrite the source address to the node's own address. `MASQUERADE` is SNAT that
picks the outgoing interface's address automatically:

```bash
iptables -t nat -A POSTROUTING -s 10.244.1.0/24 ! -o cni0 -j MASQUERADE
```

Read it as: "for packets from the pod subnet that are *not* going back out to the bridge,
replace the source with the address of whatever interface they leave by." The `! -o cni0`
part matters. Kubernetes requires that pods see each other's real addresses, so pod-to-pod
traffic must not be masqueraded.

### Connection tracking

NAT only works because of **conntrack**, the netfilter component that remembers every flow
by its 5-tuple (protocol, source and destination address and port). Only the first packet
of a connection goes through the `nat` table. Its translation is stored, and every later
packet, plus every reply, is rewritten the same way (replies in reverse), without touching
the rules again. That is also how kube-proxy keeps a connection on the same Service backend.

`conntrack -L` lists the table. A NATed flow shows a reply tuple that is not simply the
original reversed, which is how you spot NAT. The table has a size limit
(`net.netfilter.nf_conntrack_max`); when it is full the kernel drops packets that would
start new flows and logs `nf_conntrack: table full, dropping packet`. Busy nodes with lots of
short connections (DNS especially) hit this.

### MTU

The **MTU** (maximum transmission unit) is the largest packet an interface sends, normally
1500 bytes on Ethernet. Overlays wrap each packet in an extra header (VXLAN adds 50 bytes), so
pod interfaces on an overlay must be smaller (1450 on a 1500-byte network). Cloud networks
vary too: GCP's VPC default is 1460, AWS allows 9001 inside a VPC.

When MTUs disagree along a path, small packets (ping, TCP handshakes, short requests) pass
and large ones are dropped. The signature is **"the connection opens, then hangs on the first
big response"**. Routed hops can tell the sender with an ICMP "fragmentation needed" message
(path MTU discovery), but a bridge or veth just drops the oversized frame without a word, and
firewalls often drop the ICMP anyway. Test with a ping that forbids fragmentation:

```bash
ping -M do -s 1472 10.244.1.11    # 1472 + 28 bytes of headers = 1500
```

If that fails while `ping -s 1300` works, you have an MTU problem.

### Putting it together: what a CNI plugin does on ADD

When the runtime creates a pod sandbox it asks the CNI plugin to wire it. A simple bridge
plugin does, in order: create the veth pair, move one end into the pod's namespace as `eth0`,
plug the other end into the bridge (creating the bridge the first time), ask IPAM for an
address and assign it, add the pod's default route, bring everything up, and make sure
forwarding and masquerading are on. That is exactly the list the challenge breaks. Lesson l02
looks at the real plugin on your k3d cluster.

## Try it

Everything below runs inside a throwaway privileged container, so your machine's network is
untouched:

```bash
docker run --rm -it --privileged nicolaka/netshoot:v0.14 bash
```

**1. A namespace starts empty.**

```bash
ip netns add red
ip -n red link            # only lo, and it is DOWN
ip netns exec red ping -c1 -W1 127.0.0.1    # fails until lo is up
ip -n red link set lo up
ip netns exec red ping -c1 -W1 127.0.0.1
```

**2. Two namespaces, one bridge.**

```bash
ip netns add blue
ip link add br0 type bridge && ip addr add 10.99.0.1/24 dev br0 && ip link set br0 up
for ns in red blue; do
  ip link add v-$ns type veth peer name eth0 netns $ns
  ip link set v-$ns master br0 && ip link set v-$ns up
  ip -n $ns link set eth0 up
done
ip -n red addr add 10.99.0.2/24 dev eth0
ip -n blue addr add 10.99.0.3/24 dev eth0
ip netns exec red ping -c2 10.99.0.3
bridge link              # both v-* ports, state forwarding
bridge fdb show br br0 | grep -v permanent   # MACs the bridge has learned
```

**3. Break it the way the challenge does, and read the symptom.**

```bash
ip link set v-red down
ip -n red -br link show eth0     # eth0@if.. LOWERLAYERDOWN
ip link set v-red up
ip netns exec red ip route get 1.1.1.1    # "Network is unreachable": no default route
ip -n red route add default via 10.99.0.1
ip netns exec red ip route get 1.1.1.1    # now via 10.99.0.1 dev eth0
```

**4. Get out of the node.** The container's own `eth0` is its uplink.

```bash
sysctl net.ipv4.ip_forward                       # a new namespace may copy the host's value
sysctl -w net.ipv4.ip_forward=1
ip netns exec red ping -c1 -W2 1.1.1.1           # fails: forwarded, but not NATed
iptables -t nat -A POSTROUTING -s 10.99.0.0/24 ! -o br0 -j MASQUERADE
ip netns exec red ping -c1 -W2 1.1.1.1           # works if your machine has internet
iptables -t nat -L POSTROUTING -n -v             # the packet counter moved
conntrack -L 2>/dev/null | grep 1.1.1.1          # reply tuple shows the NAT
```

**5. See an MTU mismatch.** Start a listener in `blue`, send 1 MiB from `red`, then shrink
one veth and try again.

```bash
head -c 1048576 /dev/urandom > /tmp/blob
ip netns exec blue socat -u TCP-LISTEN:9000,reuseaddr OPEN:/tmp/got,creat,trunc &
sleep 1; ip netns exec red timeout 5 socat -u FILE:/tmp/blob TCP:10.99.0.3:9000; echo "exit $?"
ip link set v-blue mtu 1400
ip netns exec blue socat -u TCP-LISTEN:9000,reuseaddr OPEN:/tmp/got,creat,trunc &
sleep 1; ip netns exec red timeout 5 socat -u FILE:/tmp/blob TCP:10.99.0.3:9000; echo "exit $?"   # non-zero: timed out
ip netns exec red ping -c1 -W1 -M do -s 1472 10.99.0.3   # fails
ip netns exec red ping -c1 -W1 -M do -s 1372 10.99.0.3   # works
kill %1 2>/dev/null
```

The first transfer exits 0; the second hangs until `timeout` kills it (exit 124 or 143,
depending on which `timeout` you have). The small
ping still works, which is exactly why MTU bugs are confusing. `exit` leaves the container
and throws everything away.

## Common mistakes

- **Forgetting `lo`.** A namespace's loopback starts down; apps that talk to `localhost`
  inside the pod fail with `Connection refused` or `Network is unreachable`.
- **Bringing up only one end of a veth.** The pod side shows `NO-CARRIER`; ARP for the
  gateway never gets an answer (`ip neigh` shows `FAILED` or `INCOMPLETE`).
- **`ip_forward` off.** Pods reach the gateway address, nothing beyond. No error anywhere.
- **MASQUERADE too broad or too narrow.** Too narrow (wrong source range, wrong interface):
  outbound packets leave with the pod's source address and replies never come back, so
  connections time out. Too broad: pod-to-pod traffic is NATed and the receiver logs the
  gateway's address instead of the caller's.
- **Rule order.** `iptables -A` appends after any catch-all `DROP` and never runs. Check
  with `iptables -L CHAIN -n -v --line-numbers` and insert with `-I`.
- **Mismatched MTU.** Small requests work, large responses hang. Health checks pass, so the
  pod looks fine.
- **Expecting `ip netns list` to show Docker or containerd namespaces.** They aren't
  registered there; use `nsenter -t <pid> -n` or the runtime's tools.

## AWS ↔ GCP

| Piece | AWS | GCP |
|---|---|---|
| Default VPC MTU | 9001 inside a VPC (1500 across peering, VPN and the internet) | 1460 by default (configurable up to 8896) |
| SNAT of pod traffic leaving the VPC | NAT gateway; the VPC CNI also SNATs pods to the node's primary IP unless you turn it off | Cloud NAT; `ip-masq-agent` on nodes decides which destinations are masqueraded |
| Where conntrack limits show | node `sysctl`, set through launch templates or the node AMI | node system config (`linuxNodeConfig` sysctls) on GKE node pools |

## Check yourself

1. Two containers in one pod both try to listen on port 8080. What happens, and which Linux
   feature explains it?
2. A pod can ping its gateway but not `8.8.8.8`, and the node's packet capture on its uplink
   shows the outgoing ICMP with source `10.244.1.10`. What is missing?
3. In which chain does DNAT happen, and why there rather than in POSTROUTING?
4. Why does a NATed TCP connection keep working after the first packet, even though only the
   first packet passes the `nat` table?
5. A service on an overlay network answers `GET /health` but hangs on `GET /report`, which
   returns 40 KB. What do you check first, and with what command?
6. What does `eth0@if9` tell you, and how do you use it to find the node side of a pod's
   interface?

<details>
<summary>Answers</summary>

1. The second one fails with `address already in use`. Containers in a pod share one network
   namespace, so they share one set of ports and one `localhost`.
2. Source NAT. The packet leaves with the pod's private address, so the reply can't come
   back. Add a MASQUERADE (or SNAT) rule for the pod range in `nat/POSTROUTING`. Forwarding
   must be on too, but here the packet already left, so it is.
3. In PREROUTING (and OUTPUT for locally generated packets), because the routing decision
   has to see the new destination. POSTROUTING is after routing, which is where the source is
   rewritten.
4. Connection tracking stores the translation for the flow on the first packet; later
   packets and the replies are rewritten from the conntrack entry.
5. MTU along the path. `ping -M do -s <size>` toward the pod to find the largest packet that
   passes, and `ip link` on both ends (pod `eth0`, node veth, overlay device) to compare MTUs.
6. The interface's peer has ifindex 9 in another namespace. On the node,
   `ip -o link | grep '^9:'` names the veth that is the pod's other end.

</details>

## Further reading

- *Networking and Kubernetes* (Strong & Lancey), ch. 2 "Linux Networking" and ch. 3
  "Container Networking Basics".
- *Core Kubernetes* (Vyas & Love), ch. 5 "CNIs and providing the Pod with a network".
- `man 8 ip-netns`, `man 8 ip-link` (veth, bridge), `man 8 ip-route`, `man 8 bridge`,
  `man 8 iptables`, `man 8 iptables-extensions` (MASQUERADE, conntrack), `man 8 conntrack`.
- Kernel docs on IP sysctls (`ip_forward`, `rp_filter`):
  <https://docs.kernel.org/networking/ip-sysctl.html>
- nftables wiki, netfilter hooks: <https://wiki.nftables.org/wiki-nftables/index.php/Netfilter_hooks>
- Kubernetes network plugins and the `br_netfilter` requirement:
  <https://kubernetes.io/docs/concepts/extend-kubernetes/compute-storage-net/network-plugins/>
