# l01 challenge: the node whose pods can't get out

**Type:** break/fix. **Time:** 30-50 minutes. **Needs:** Docker (the lab runs one
privileged container; nothing on your machine's own network is changed).

## Setup

```bash
./setup.sh
```

This starts two containers on a private Docker network:

| Container | Plays the part of | What's inside |
|---|---|---|
| `m06-l01-node` | a Kubernetes node | a bridge `cni0` (10.244.1.1/24) and two pods as network namespaces: `pod-a` (10.244.1.10) and `pod-b` (10.244.1.11), each wired to the bridge with a veth pair (`veth-a`, `veth-b` on the node side) |
| `m06-l01-internet` | the outside world | a web server with `/index.html` and a 2 MiB `/blob`. It has no idea 10.244.0.0/16 exists. |

Work inside the node:

```bash
docker exec -it m06-l01-node bash
ip netns exec pod-a bash        # a shell "inside" pod-a
```

The node image has `ip`, `bridge`, `iptables`, `nft`, `conntrack`, `tcpdump`, `ping`,
`curl`, `socat` and `nc`. The script that built the node is `node/bootstrap.sh`.

## The ticket

> **NET-5120** · Priority: high
>
> New node image went out this morning with our hand-rolled pod networking (see the
> bootstrap script). Reports from the two pods on it:
>
> - pod-a: "nothing works at all, not even the gateway."
> - pod-b: "I can ping pod-a, but the moment I send it anything real the connection just
>   hangs. Also I can't reach anything outside the node."
>
> The network team also asks that we keep to the cluster's model: pods talk to each other
> with their own addresses, no NAT between pods; traffic leaving the node goes out as the
> node's address. The internet side is not ours to change.

## Done when

`./verify.sh` prints PASS. It sends real traffic and checks that:

- `pod-a` and `pod-b` keep their addresses and can ping each other;
- a TCP connection from `pod-a` to `pod-b` arrives with source address `10.244.1.10`
  (no NAT between pods);
- a 1 MiB transfer arrives intact in both directions between the pods;
- both pods can fetch from the internet container, and `pod-b` can download the 2 MiB
  `/blob` intact;
- the internet container has not been given a route to the pod range.

There is more than one fault. `verify.sh` reports the first thing a packet trips over.

## Rules

- No AI assistance. Use `ip`, `bridge`, `iptables -S` / `nft list ruleset`, `tcpdump`,
  `sysctl`, `man ip-link`, `man ip-route`, `man iptables-extensions`.
- Diagnose from the live state before you read `node/bootstrap.sh`. For each fault, write the
  evidence in `MY-NOTES.md` before you change anything.
- One change at a time, and re-run `./verify.sh` after each.
- Don't change the internet container, and don't move pods out of their namespaces.

## Clean up

```bash
./teardown.sh
```
