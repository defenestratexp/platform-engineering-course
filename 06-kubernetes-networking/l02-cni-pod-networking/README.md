# l02 CNI and pod networking

By the end you can state the rules every Kubernetes pod network must follow, explain what a
CNI plugin does when a pod starts, tell an overlay from a routed network by looking at a
node, and find any pod's IP, node, veth and route with nothing but `kubectl` and the node's
own tools.

## Why it matters on a platform team

Pod IP addressing is planned once and lived with for years. The pod range caps how many
nodes and pods a cluster can hold; the CNI decides whether pod traffic is encapsulated,
whether pods are reachable from the VPC, and how many pods fit on a node. On EKS, running
out of pod IPs in a subnet is a real outage; on GKE, an undersized secondary range stops the
cluster from growing. And when one pod can't reach another, the first job is always to find
where each one lives on the network.

## Concepts

### The Kubernetes network model

Kubernetes doesn't ship a pod network. It sets rules and lets a plugin implement them:

1. **Every pod gets its own IP address.** All containers in the pod share it (they share one
   network namespace, see l01).
2. **Pods can reach every other pod, on any node, without NAT.** The address a pod sends
   from is the address the receiver sees.
3. **Agents on a node (the kubelet, for example) can reach every pod on that node.**
4. **The IP a pod sees on its own interface is the IP everyone else uses for it.**

Why one IP per pod? Because then nobody negotiates ports. Two web servers on one node can
both listen on port 80, software runs on its normal ports, and nothing rewrites
addresses inside the cluster. The cost is that the cluster must hand out and route an
address for every pod, which is the CNI's job.

Services (l03) are a separate layer on top: a stable virtual IP that maps to pod IPs. A
Service can only work if the pod IPs behind it are reachable, so a broken pod network looks
like a broken Service.

### Who hands out which addresses

Three ranges, and they must never overlap with each other or with anything the cluster has
to reach (the node network, peered VPCs, the office VPN):

| Range | Example (k3s defaults) | Allocated by |
|---|---|---|
| Node addresses | the Docker network in k3d, a VPC subnet in the cloud | the infrastructure |
| Pod range (cluster CIDR) | `10.42.0.0/16` | split into one **pod CIDR per node** by the kube-controller-manager (`--allocate-node-cidrs`, `--cluster-cidr`, `--node-cidr-mask-size`), visible as `spec.podCIDR` on each Node; some CNIs (Calico IPAM, AWS VPC CNI) use their own scheme instead |
| Service range | `10.43.0.0/16` | the kube-apiserver (`--service-cluster-ip-range`), one ClusterIP per Service |

The arithmetic matters. A `/16` pod range with a `/24` per node gives 256 nodes, and each
node can hold at most ~250 pod IPs (the kubelet's default limit is 110 pods per node anyway).
Need 400 nodes? You needed a bigger range at creation time. Pod ranges are very hard to
change on a running cluster.

### CNI: the contract between the runtime and the plugin

**CNI** (Container Network Interface) is a small specification. When the kubelet asks the
container runtime (containerd, CRI-O) to create a pod sandbox, the runtime:

1. creates the pod's network namespace;
2. reads the network configuration from its CNI config directory (conventionally
   `/etc/cni/net.d/`; k3s uses `/var/lib/rancher/k3s/agent/etc/cni/net.d/`);
3. runs the plugin **binary** named in the config, passing the config as JSON on stdin and
   the operation in environment variables: `CNI_COMMAND=ADD`, `CNI_NETNS` (the namespace
   path), `CNI_IFNAME=eth0`, `CNI_CONTAINERID`;
4. reads back a JSON **result** listing the interfaces created and the IPs assigned.

The verbs are **ADD** (wire this sandbox up), **DEL** (tear it down, called when the pod
goes away, and it must succeed even if things are half-gone), **CHECK** (is it still
right?), **VERSION**, and in spec 1.1 also **STATUS** and **GC**. Only the runtime calls
the plugin, and it does so once per pod start and stop. The plugin is not a daemon (though many plugins
talk to a daemon of their own).

Two more ideas from the spec:

- **IPAM** (IP address management) is delegated to a separate plugin with the same
  calling convention. `host-local` keeps reservations as files on the node: one file per
  allocated IP, named after the IP, containing the container ID.
- **Chaining.** A `.conflist` runs several plugins in order, each receiving the previous
  result. k3s chains `flannel` (which delegates to the `bridge` plugin and `host-local` IPAM)
  with `portmap` (for `hostPort`) and `bandwidth` (traffic shaping).

If no CNI config exists on a node, the kubelet reports the node `NotReady` with
`network plugin not ready`, and ordinary pods (CoreDNS included) stay `Pending`. Static and
`hostNetwork` pods still run, which is why a fresh cluster's control plane comes up before
its network does.

### Getting packets between nodes

Within a node, every CNI does roughly what l01 did by hand: a veth per pod, plugged into a
bridge or routed individually. Between nodes, plugins take one of three approaches.

**Overlay (encapsulation).** Pod packets are wrapped in another packet addressed node to
node. The underlying network only ever sees node addresses, so it needs no knowledge of pods.
Flannel's VXLAN backend (the k3d default) does this: each node has a `flannel.1` VXLAN device;
a route says "the other node's pod CIDR goes via `flannel.1`"; the kernel wraps the frame in
UDP (Flannel uses port 8472) and sends it to the other node's real IP. Cost: about 50 bytes of
header per packet, so pod MTU drops to 1450 on a 1500-byte network, plus some CPU. Pods are
not reachable from outside the cluster by their IPs.

**Routed (native L3).** No wrapping; every node gets routes to every other node's pod
block. Calico in BGP mode does this: it runs a BGP daemon on each node to exchange routes,
gives each pod a `/32` route to its own `cali*` veth, and adds a `blackhole` route for unused
addresses in its own block. Needs a network that will carry pod-addressed packets (or BGP
peering with the routers).

**Cloud-native (VPC addresses).** The pod gets a real address from the cloud network, so the
VPC itself routes pod traffic and pods are reachable from anything in the VPC.

- **GKE VPC-native**: each node's subnet has a **secondary range** for pods (and another for
  Services); each node gets a slice of it as an **alias IP range**. No overlay. Default 110
  pods per node means a `/24` slice per node, so the secondary range size caps node count.
- **AWS VPC CNI** (EKS default): pods get **secondary IPs on the node's ENIs** (elastic
  network interfaces), straight from the subnet. Each instance type has a fixed number of
  ENIs and IPs per ENI, which caps pods per node (for example, an `m5.large` tops out at 29
  pods). Every pod takes a subnet address, and the agent keeps spare IPs "warm" on each node,
  so busy clusters **exhaust their subnets**: pods stick in `ContainerCreating` with
  `failed to assign an IP address to container`. Fixes are prefix delegation (a `/28` per ENI
  slot), custom networking (pods in a separate, larger subnet, often from `100.64.0.0/10`),
  or tuning the warm-IP settings.

**eBPF dataplanes.** Cilium (and GKE **Dataplane V2**, which is Cilium) attach eBPF programs
in the kernel to move packets, enforce NetworkPolicy and implement Services without
iptables. It can run in overlay or native routing mode. When you debug one, `iptables-save`
shows little; you use `cilium` CLI commands and Hubble flow logs instead.

### hostNetwork

A pod with `hostNetwork: true` gets no namespace of its own: it shares the node's. Its "pod
IP" is the node's IP, it has no veth, and its ports are the node's ports (two such pods on
one node can't use the same port). CNI agents, kube-proxy and node exporters run this way.
Use it sparingly: it bypasses NetworkPolicy and widens the blast radius. By default such a pod
also gets the node's DNS settings; see l04 for `ClusterFirstWithHostNet`.

### Finding a pod on the network

The questions, in order, and where each answer lives:

1. **Which node, which IP?** `kubectl get pod -o wide` (`spec.nodeName`, `status.podIP`).
2. **Which pod CIDR does that node own?** `kubectl get node NAME -o jsonpath='{.spec.podCIDR}'`.
   On Flannel the node annotations also show the VXLAN details.
3. **Which veth on the node?** Inside the pod, `eth0@ifN` (or `/sys/class/net/eth0/iflink`)
   gives the peer's interface index; on the node, `ip -o link` lists interfaces by index. For
   pods with no shell, get the sandbox's network namespace from the runtime:
   `crictl pods --name POD -q` gives the sandbox ID, `crictl inspectp ID` gives its namespace
   path, and `ip netns exec` (or `nsenter --net=PATH`) runs commands in it. The CNI's cached
   result file (`/var/lib/cni/results/` on k3s) also records the interfaces it created.
4. **Which route?** Ask the kernel, don't read the table by eye: `ip route get POD_IP` on the
   pod's node (expect the bridge, `cni0`) and on another node (expect the overlay device, with
   the other node's `flannel.1` address as the next hop).

## Try it

```bash
kubectl config use-context k3d-practice
kubectl create namespace m06-try
kubectl -n m06-try create deployment web --image=busybox:1.36.1 --replicas=4 -- sleep 100000
kubectl -n m06-try rollout status deploy/web
kubectl -n m06-try get pods -o wide            # IPs from two different /24s
kubectl get nodes -o custom-columns=NAME:.metadata.name,PODCIDR:.spec.podCIDR
```

**1. The CNI config and binaries on a node.**

```bash
NODE=k3d-practice-agent-0
docker exec $NODE cat /var/lib/rancher/k3s/agent/etc/cni/net.d/10-flannel.conflist
docker exec $NODE ls /var/lib/rancher/k3s/data/cni/        # the plugin binaries
docker exec $NODE cat /run/flannel/subnet.env               # this node's slice and MTU
```

**2. IPAM's bookkeeping.** One file per allocated address, holding the sandbox ID:

```bash
docker exec $NODE ls /var/lib/cni/networks/cbr0/
docker exec $NODE crictl pods --namespace m06-try           # compare the POD IDs
```

**3. From pod to veth.** Pick a pod on `$NODE`:

```bash
POD=$(kubectl -n m06-try get pods -o wide --no-headers | awk -v n=$NODE '$7==n {print $1; exit}')
kubectl -n m06-try exec $POD -- ip -o link show eth0         # eth0@ifNN: NN is the peer's index
kubectl -n m06-try exec $POD -- cat /sys/class/net/eth0/iflink
docker exec $NODE ip -o link | grep "^$(kubectl -n m06-try exec $POD -- cat /sys/class/net/eth0/iflink):"
docker exec $NODE ip -o link show master cni0 | wc -l        # every pod veth is plugged into cni0
```

**4. The same without exec.** This works for any pod, shell or not:

```bash
SB=$(docker exec $NODE crictl pods --namespace m06-try --name "^$POD\$" -q)
docker exec $NODE crictl inspectp $SB | jq -r '.info.runtimeSpec.linux.namespaces[] | select(.type=="network") | .path'
docker exec $NODE ip netns list | head -3                    # the same cni-... names
```

**5. Routes, local and remote.**

```bash
IP=$(kubectl -n m06-try get pod $POD -o jsonpath='{.status.podIP}')
docker exec $NODE ip route get $IP                           # dev cni0
docker exec k3d-practice-server-0 ip route get $IP           # via 10.42.x.0 dev flannel.1
docker exec k3d-practice-server-0 ip route | grep flannel
docker exec k3d-practice-server-0 ip -d link show flannel.1  # vxlan id 1 ... dstport 8472, mtu 1450
docker exec k3d-practice-server-0 ip neigh show dev flannel.1   # the other node's VTEP MAC
```

**6. Watch the encapsulation.** The k3d node image has no `tcpdump`, so borrow the node's
network namespace with a throwaway debug container (this changes nothing on the node):

```bash
docker run --rm --network container:k3d-practice-server-0 nicolaka/netshoot:v0.14 \
    timeout 15 tcpdump -ni eth0 -c 6 udp port 8472
```

While it runs, ping a pod on `$NODE` from a pod on the server node, in another terminal:

```bash
SRV=$(kubectl -n m06-try get pods -o wide --no-headers | awk '$7=="k3d-practice-server-0" {print $1; exit}')
kubectl -n m06-try exec $SRV -- ping -c2 $IP
```

Each captured line is a UDP packet between the two node IPs (tcpdump labels port 8472 `OTV`),
followed by the pod packet inside it. You may catch other pods' traffic too, such as DNS
queries crossing to CoreDNS: everything between nodes goes through the tunnel.

**Clean up:** `kubectl delete namespace m06-try`

## Common mistakes

- **Overlapping ranges.** Pod or Service range overlapping the node network, a peered VPC or
  the VPN: traffic for one goes to the other. Symptom: timeouts to a subset of destinations,
  no errors anywhere.
- **Trusting `kubectl get netpol` on a CNI that doesn't enforce policy.** Flannel alone
  ignores NetworkPolicy. The objects are accepted and do nothing (see l06).
- **Forgetting the overlay MTU.** A pod MTU equal to the node MTU on an overlay: small
  requests work, large ones hang (l01).
- **Assuming pod IPs are stable.** Every pod replacement gets a new IP. StatefulSets give a
  stable *name*, not a stable address.
- **Debugging the wrong layer.** "Service doesn't answer" may be a pod network fault. Test
  pod IP to pod IP across nodes first, then the Service.
- **IP exhaustion on AWS VPC CNI.** `kubectl describe pod` shows
  `failed to assign an IP address to container`; the subnet's free-address count in the VPC
  console is near zero.

## AWS ↔ GCP

| Topic | EKS | GKE |
|---|---|---|
| Default CNI | AWS VPC CNI: pod IPs are secondary IPs on the node's ENIs, from the node's subnet | VPC-native: pod IPs from a subnet secondary range, a slice per node as alias IPs |
| Pods per node limit | set by instance type (ENIs × IPs per ENI), raised with prefix delegation | `maxPodsPerNode` (default 110), which sets the per-node slice size |
| Running out | subnet exhaustion: pods stuck in `ContainerCreating` | secondary range exhaustion: nodes can't be added; add another pod range |
| eBPF dataplane | Cilium (self-managed), or VPC CNI with its eBPF-based policy agent | Dataplane V2 (managed Cilium): replaces kube-proxy and enforces NetworkPolicy |
| Overlay | none by default; custom networking uses a second subnet, still native | none in VPC-native mode |

## Check yourself

1. A node shows `NotReady` with `network plugin not ready` and CoreDNS is `Pending`, but the
   API server pod is running. Why does the API server run?
2. What does the runtime pass to a CNI plugin, and how? What does it get back?
3. Your cluster uses a `/17` pod range and `/24` per node. How many nodes can it have?
4. From `ip route` on a node you see `10.42.3.0/24 via 10.42.3.0 dev flannel.1 onlink`. What
   is `10.42.3.0` here, and what happens to a packet sent to `10.42.3.17`?
5. An EKS cluster's pods are stuck in `ContainerCreating` after a scale-up, with an IP
   assignment error. Name two fixes.
6. Why does a `hostNetwork` pod have no veth, and what does that mean for NetworkPolicy?

<details>
<summary>Answers</summary>

1. Control-plane pods there are static pods using the host network, so they need no CNI. Pods
   that need a pod network can't start until a CNI config appears on the node.
2. The network config as JSON on stdin, and the operation and context as environment
   variables (`CNI_COMMAND`, `CNI_NETNS`, `CNI_IFNAME`, `CNI_CONTAINERID`, `CNI_PATH`). It
   gets back JSON listing the interfaces created and the IPs (and routes, DNS) assigned.
3. 2^(24-17) = 128 nodes.
4. It is the other node's `flannel.1` (VTEP) address, used as a next hop on the VXLAN device.
   The kernel wraps the packet in VXLAN/UDP and sends it to that node's real IP (found through
   the neighbour and forwarding entries Flannel programmed); that node unwraps it and delivers
   it through its `cni0` bridge.
5. Enable prefix delegation (more IPs per ENI slot), move pods to larger subnets with custom
   networking (for example from `100.64.0.0/10`), or lower the warm-IP settings so nodes hoard
   fewer spare addresses. Bigger or more subnets also work.
6. It shares the node's network namespace, so there is nothing to connect. Its traffic comes
   from the node's IP, so pod-selector-based NetworkPolicy doesn't apply to it the way it does
   to normal pods.

</details>

## Further reading

- *Networking and Kubernetes* (Strong & Lancey), ch. 4 "Kubernetes Networking Introduction".
- *Core Kubernetes* (Vyas & Love), ch. 5 "CNIs and providing the Pod with a network".
- The Kubernetes network model:
  <https://kubernetes.io/docs/concepts/services-networking/#the-kubernetes-network-model>
- Cluster networking and plugin list:
  <https://kubernetes.io/docs/concepts/cluster-administration/networking/>
- CNI specification: <https://github.com/containernetworking/cni/blob/main/SPEC.md>
- Flannel backends: <https://github.com/flannel-io/flannel/blob/master/Documentation/backends.md>
- GKE VPC-native clusters and IP planning:
  <https://cloud.google.com/kubernetes-engine/docs/concepts/alias-ips>
- Amazon VPC CNI and IP address management:
  <https://docs.aws.amazon.com/eks/latest/best-practices/vpc-cni.html>
- Cilium networking concepts: <https://docs.cilium.io/en/stable/network/concepts/>
