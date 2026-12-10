# l08 Debugging network incidents at scale

By the end you can take a vague "the service can't reach X" ticket, find which layer is
failing (DNS, Service routing, the pod's listener, policy, MTU, connection tracking, NAT,
kube-proxy, CoreDNS) with evidence for each step, and use the standard tools from inside the
cluster without changing the workload.

## Why it matters on a platform team

Network incidents are the ones where everyone is sure it's someone else's fault: the app
team says the network is broken, the network team says the app isn't listening. The platform
team is in the middle and needs a method that produces evidence at each layer quickly. At
scale, a new class of failure appears that never shows up on a laptop: shared tables and port
pools running out (conntrack, NAT ports, neighbour tables), control-plane lag in programming
the data plane, and DNS servers buckling under load.

## Concepts

### Start with the symptom, precisely

Before touching anything, pin down four things. They decide where to look.

1. **Who → what.** Which source (pod, node, namespace, outside) to which destination (name,
   IP, port). "Checkout can't reach payments" becomes "pods of `checkout` in `shop` can't
   reach `payments.pay.svc:443`".
2. **The exact error.** Each layer fails in its own way:

   | Error | Usually means |
   |---|---|
   | `NXDOMAIN`, `no such host`, `bad address`, `Name or service not known` | the name doesn't exist, or the search list didn't find it |
   | DNS lookup **timeout** (`i/o timeout` to the DNS server, `connection timed out; no servers could be reached`) | the client can't reach DNS: egress policy, CoreDNS down or overloaded |
   | `connection refused` (TCP reset) | something actively said no: nothing listening on that IP:port, a Service with no ready endpoints, or a policy that rejects (k3s's kube-router) |
   | connect **timeout** | packets dropped silently: a policy or firewall that drops, a routing problem, a dead node, a Service port that doesn't exist |
   | connects, then hangs on large responses | MTU / fragmentation |
   | works, but sometimes takes exactly 5 s extra | DNS packet loss and retry (classically a conntrack race on UDP) |
   | `502`/`503`/`504` from a proxy | the proxy is fine; its backend isn't (health checks, endpoints, timeouts) |
   | TLS errors | the TCP path works; look at certificates, SNI and trust |

3. **All or some.** All pods, or only some? All destinations, or one? Only from one node?
   Only big requests? Only under load? A failure confined to one node points at that node
   (its conntrack table, its CNI agent, its kube-proxy). A failure for one source deployment
   points at something specific to it (its policies, its DNS config, its sidecar).
4. **Since when, and what changed.** Deploys, policy changes, node upgrades, scale events.

### Walk the path, one layer at a time

A request from a client pod to `http://catalog/products` crosses, in order:

1. **Name resolution.** The pod's resolver reads `/etc/resolv.conf` (search list,
   `ndots:5`), sends a query to the cluster DNS Service, kube-proxy forwards that to a
   CoreDNS pod, CoreDNS answers from its records or forwards upstream.
2. **The Service.** The client connects to the ClusterIP and Service `port`. kube-proxy's
   rules (iptables, nftables or IPVS) on the **client's node** translate it to one ready
   endpoint's pod IP and `targetPort`.
3. **Policy on the way out and in.** Egress policy for the client pod, ingress policy for the
   server pod, enforced by the CNI or its policy agent on each node.
4. **Pod-to-pod routing.** Same node: through the node's bridge or routes. Other node: the
   CNI's tunnel or the VPC's routes. MTU matters here.
5. **The listener.** The server process must be listening on the pod's IP (or `0.0.0.0`) on
   that port. A process bound to `127.0.0.1` accepts connections only from inside its own
   pod, so its own probes can pass while every other pod gets `connection refused`.
6. **The application.** Only now is it the app's fault.

Test each layer **from the same place the failing client runs**, and **skip layers on
purpose**: if the name fails, try the ClusterIP; if the ClusterIP fails, try a pod IP and
the target port directly; if the pod IP fails from outside, try `localhost` from inside the
pod. Each skip tells you which layer is broken.

### The toolbox

- **A debug pod with tools.** `nicolaka/netshoot` has `dig`, `curl`, `nc`, `tcpdump`, `ss`,
  `ip`, `iptables`, `conntrack`, `mtr` and more. Run it as a throwaway pod in the same
  namespace (and with the same labels, if policy might depend on them).
- **Ephemeral containers** (`kubectl debug <pod> --image=... --target=<container>`) add a
  temporary container **inside a running pod**, sharing its network namespace and (with
  `--target`) its process namespace. You see the pod's own sockets (`ss -ltnp` shows what is
  listening and on which address) and can `tcpdump` its traffic, without restarting it or
  adding tools to the image. `--profile=netadmin` grants the capabilities `tcpdump` needs.
- **Node debugging** (`kubectl debug node/<name> --profile=sysadmin`) runs a pod in the
  node's namespaces, for host-level state: `conntrack`, `iptables-save`, `ip route`, `dmesg`.
- **`dig`**: `dig +search +short catalog` uses the search list the way the app does; `dig
  @<coredns-pod-ip> name` tests one DNS server; the `Query time` line shows latency.
- **`curl -w`** splits a request's time into phases:
  `-w 'dns=%{time_namelookup} connect=%{time_connect} tls=%{time_appconnect} ttfb=%{time_starttransfer} total=%{time_total}\n'`.
  A slow `dns` and a slow `ttfb` are different incidents.
- **`nc -zv -w 2 host port`**: does a TCP connection open? Refused and timed out are
  different answers.
- **`tcpdump -nn`**: always `-nn` (no name lookups; they're slow and hide addresses). A SYN
  with no SYN-ACK means the packet is dropped before the server answers, or the answer is
  lost on the way back. A SYN answered by RST means the destination refused.
- **`mtr`** traces routed paths hop by hop. It's useful for pod IPs, nodes and external
  destinations, **not for ClusterIPs**: a ClusterIP is not routed anywhere, only translated
  for TCP/UDP connections, so mtr's probes wander off toward your default gateway.
- **`conntrack -S`** and **`conntrack -C`**: connection-tracking statistics and the current
  entry count on a node (see below).

### Failures that only appear at scale

**Connection tracking (conntrack) exhaustion.** Linux tracks every connection that goes
through NAT, and kube-proxy's Service translation is NAT, so every Service connection uses a
conntrack entry on the node. The table has a fixed limit
(`/proc/sys/net/netfilter/nf_conntrack_max`). When it fills, the kernel logs
`nf_conntrack: table full, dropping packet` and new connections time out at random, on that
node only. Short-lived connections without keep-alive, and long timeouts for closed
connections, fill it fastest. Evidence: `conntrack -C` near the max, `drop` and
`early_drop` climbing in `conntrack -S`, the node exporter's `node_nf_conntrack_entries`
against `node_nf_conntrack_entries_limit`. Fixes: connection reuse in clients, a bigger
table (kube-proxy sets it from `--conntrack-max-per-core`), shorter timeouts.

**Conntrack races and DNS.** When a client sends the A and AAAA queries for a name at the
same moment from the same socket, two UDP packets can race to create the same conntrack
entry; one loses and is dropped, and the resolver waits its full timeout (5 seconds by
default) before retrying. Symptom: occasional lookups take exactly 5 s. Evidence:
`insert_failed` rising in `conntrack -S`. Fixes: NodeLocal DNSCache (pods talk to a cache on
their own node, which uses TCP upstream), or resolver options such as `single-request-reopen`
where the libc supports it.

**SNAT port exhaustion.** Traffic leaving the cluster to an external address is translated
to the node's IP (or a NAT gateway's IP). One source IP talking to one destination IP and
port has at most about 64,000 source ports, and each NAT product sets its own lower limits
per VM or per destination. Many short connections to one external API from one node or NAT
address run out of ports, and new connections fail or time out while the destination is
fine. Evidence: AWS NAT gateway's `ErrorPortAllocation` metric, Cloud NAT dropped packets with
reason `OUT_OF_RESOURCES`, or conntrack entries piling up toward one destination. Fixes:
connection pooling, more NAT IPs or more ports per VM, spreading load.

**kube-proxy sync lag.** kube-proxy turns EndpointSlice changes into node rules. In iptables
mode, a sync rewrites large rule sets; in a cluster with thousands of Services and endpoints
that can take seconds, during which new pods aren't reachable and deleted pods still receive
traffic (connections refused or timing out during rollouts). Evidence:
`kubeproxy_sync_proxy_rules_duration_seconds` and
`kubeproxy_network_programming_duration_seconds` histograms rising. Fixes: the nftables or
IPVS proxy mode, or an eBPF data plane that replaces kube-proxy (Cilium, GKE Dataplane V2),
and fewer, larger Services.

**CoreDNS overload.** Every pod's lookups go to a few CoreDNS pods. With `ndots:5`, one
lookup of an external name can become several queries (each search domain first; see the
`i3` drill in this module). Signs: rising `coredns_dns_request_duration_seconds`, `SERVFAIL`
in `coredns_dns_responses_total`, CoreDNS pods CPU-throttled or OOM-killed, timeouts only for
names that need upstream forwarding. Fixes: more replicas (or the cluster-proportional
autoscaler), NodeLocal DNSCache, fully qualified external names (a trailing dot) or a lower
`ndots` for chatty workloads, caching in the app.

**MTU.** Overlays add headers (VXLAN about 50 bytes), so the pod interface's MTU must be
smaller than the node's. If any hop has a smaller MTU than the endpoints think, and ICMP
"fragmentation needed" messages are blocked, small packets pass and large ones vanish: the
TCP handshake and small requests succeed, big responses hang. Test with
`ping -M do -s <size>` (don't fragment) between pods and nodes, and compare `ip link` MTUs.

**Neighbour table overflow.** Nodes with very many peers on the same L2 segment can overflow
the kernel's ARP/neighbour table (`neighbour table overflow` in `dmesg`), dropping traffic to
some destinations. The `net.ipv4.neigh.default.gc_thresh*` sysctls raise the limits.

### Reading metrics before you reach for tcpdump

At scale you rarely catch the failure live. Check the graphs first:

- **CoreDNS**: request rate, latency, response codes, forward errors, cache hit ratio.
- **kube-proxy**: sync duration and network programming latency.
- **Nodes**: conntrack entries vs limit, TCP retransmits
  (`node_netstat_Tcp_RetransSegs`), listen-queue overflows (`node_netstat_TcpExt_ListenOverflows`),
  interface drops.
- **The CNI**: agent health and its own drop counters (Cilium/Hubble drop reasons, Calico's
  Felix metrics).
- **Cloud**: NAT port allocation errors, load-balancer backend health, VPC flow logs.

A failure that correlates with one node, one time of day, or one rollout narrows the search
before you open a shell.

## Try it

```bash
kubectl config use-context k3d-practice
kubectl create namespace l08-try
kubectl config set-context --current --namespace l08-try
kubectl create deployment web --image=nginx:1.27-alpine
kubectl expose deployment web --port 80
kubectl run tools --image=nicolaka/netshoot:v0.13 -- sleep 3600
kubectl rollout status deploy/web && kubectl wait --for=condition=Ready pod/tools --timeout=180s
```

**1. DNS, the way the app sees it, and the full name.**

```bash
kubectl exec tools -- dig +short +search web
kubectl exec tools -- dig web.l08-try.svc.cluster.local +noall +answer +stats
```

**2. Time a request by phase.**

```bash
kubectl exec tools -- curl -s -o /dev/null \
  -w 'dns=%{time_namelookup} connect=%{time_connect} ttfb=%{time_starttransfer} total=%{time_total} code=%{http_code}\n' \
  http://web.l08-try.svc.cluster.local/
```

**3. Refused, or timed out?**

```bash
kubectl exec tools -- nc -zv -w 2 web 80
kubectl exec tools -- nc -zv -w 2 web 81
```

Port 81 isn't a port of the Service, so no rule translates it and the connection to the
ClusterIP times out. Now point the Service at a port nothing listens on and compare:

```bash
kubectl patch service web --type=json -p '[{"op":"replace","path":"/spec/ports/0/targetPort","value":8080}]'
kubectl exec tools -- nc -zv -w 2 web 80
sleep 3; kubectl exec tools -- nc -zv -w 2 web 80
kubectl patch service web --type=json -p '[{"op":"replace","path":"/spec/ports/0/targetPort","value":80}]'
```

The first attempt may still succeed: kube-proxy needs a moment to reprogram the node's rules
after the change. That's sync lag in miniature. A few seconds later, `Connection refused`.

**4. Look inside the server pod without changing it.** An ephemeral container shares the
pod's network namespace. Show the listening sockets, then capture a request:

```bash
POD=$(kubectl get pod -l app=web -o jsonpath='{.items[0].metadata.name}')
kubectl debug -it "$POD" --image=nicolaka/netshoot:v0.13 --target=nginx --profile=netadmin -- bash
# inside the debug container:
ss -ltnp                                # nginx on 0.0.0.0:80: reachable on the pod IP
tcpdump -i any -nn -c 6 tcp port 80     # then, in another terminal:
                                        #   kubectl exec tools -- curl -s -o /dev/null http://web/
exit
```

You'll see the SYN, SYN-ACK, ACK and the `GET`. An ephemeral container can't be removed
once added; it stops when its process exits, and goes away with the pod.

**5. Node-level conntrack.**

```bash
kubectl debug node/k3d-practice-agent-0 -it --image=nicolaka/netshoot:v0.13 --profile=sysadmin -- \
  sh -c 'conntrack -S; echo entries: $(conntrack -C) of max $(cat /proc/sys/net/netfilter/nf_conntrack_max)'
```

Read `insert_failed`, `drop` and `early_drop`. All zeros is healthy. The command leaves a
completed `node-debugger-...` pod behind in the namespace; deleting the namespace removes it.

**6. Why mtr doesn't help with a ClusterIP.**

```bash
kubectl exec tools -- mtr -n -r -c 2 web.l08-try.svc.cluster.local
```

The hops head out toward the internet: the ClusterIP isn't a routed address.

**Clean up:**

```bash
kubectl config set-context --current --namespace default
kubectl delete namespace l08-try
```

## Common mistakes

- **Changing things before writing down the symptom.** Three edits later, nobody knows which
  one mattered, and the original evidence is gone.
- **Testing from the wrong place.** `curl` from your laptop through a port-forward bypasses
  DNS, the Service, kube-proxy and policy. Test from a pod in the same namespace, with the
  same labels as the failing client when policy is involved.
- **Trusting `Ready`.** Readiness probes run where the kubelet runs them. An exec probe runs
  *inside* the container, so it reaches `127.0.0.1` even when nothing else can; an HTTP probe
  hits the pod IP. A green pod doesn't prove other pods can connect.
- **Reading "refused" as "the app is down".** It can be a Service with no ready endpoints, a
  `targetPort` that nothing listens on, a listener on `127.0.0.1`, or a rejecting policy.
- **Deleting the NetworkPolicy to "see if it's the policy".** It is a fine experiment in a
  scratch namespace; in production it's a security incident. Add the missing allow instead,
  and prove the denied flows are still denied.
- **Blaming DNS for everything, or for nothing.** Check it first and quickly with `dig`, then
  move on.
- **Using `tcpdump` without `-nn`.** It stalls on reverse lookups, possibly through the very
  DNS you're debugging.

## AWS ↔ GCP

| | AWS | GCP |
|---|---|---|
| Trace a path through the cloud network | VPC Reachability Analyzer | Network Intelligence Center Connectivity Tests |
| Flow logs | VPC Flow Logs | VPC Flow Logs |
| NAT port exhaustion | NAT gateway `ErrorPortAllocation` metric | Cloud NAT dropped packets (reason `OUT_OF_RESOURCES`), NAT logs |
| Policy drops in the cluster | VPC CNI network policy logs; Cilium/Hubble if used | Dataplane V2 network policy logging |
| Node-level access | SSM Session Manager, or `kubectl debug node/...` | `gcloud compute ssh` via IAP, or `kubectl debug node/...` |

## Check yourself

1. A client gets `connection refused` from `http://catalog/` but the catalog pods are
   `Ready`. Name three different causes and the one command that tells each apart.
2. Lookups of external names sometimes take 5 s, but cluster names are always fast. Which two
   mechanisms might explain it, and which counter or metric separates them?
3. New connections fail at random, but only for pods on one node, and only during the busy
   hour. What do you check on that node first?
4. Why is `mtr` to a ClusterIP meaningless, and what do you test instead?
5. Small API responses work; large downloads from the same service hang. Which layer, and how
   do you prove it?
6. After a default-deny rollout in one namespace, a deployment can't reach anything. What do
   you check before anything else?

<details>
<summary>Answers</summary>

1. No ready endpoints for the Service, or endpoints that don't match the port (`kubectl get
   endpointslices -l kubernetes.io/service-name=catalog` shows the pod IPs and ports; compare
   with the container's port). A process listening only on `127.0.0.1` (`ss -ltnp` in an
   ephemeral container shows the bound address). A policy that rejects (k3s), visible with
   `kubectl get networkpolicy` and confirmed by connecting to the pod IP from a pod that
   policy allows.
2. A conntrack insert race on parallel UDP queries (`insert_failed` in `conntrack -S` on the
   node), or CoreDNS struggling with upstream forwarding or the extra search-list queries
   from `ndots:5` (CoreDNS forward latency and request counts; `dig` showing the expansions).
   The fact that cluster names are fast points away from basic reachability.
3. Conntrack: `conntrack -C` against `nf_conntrack_max`, `drop`/`early_drop` in `conntrack -S`,
   and `dmesg` for `table full, dropping packet`. Then SNAT/NAT ports if the failing
   connections all go to one external destination.
4. A ClusterIP is not routed. It exists only in the kube-proxy translation rules for TCP/UDP
   connections, so mtr's probes follow the default route. Test the Service with `nc` or `curl`,
   and trace the backend pod IPs (or nodes) with `mtr` instead.
5. MTU on the path (overlay, tunnel or VPN with a smaller MTU, with ICMP blocked). Prove it
   with `ping -M do -s <size>` between the two ends to find the largest size that passes, and
   compare interface MTUs with `ip link`.
6. DNS: whether the deployment's pods are allowed egress to the cluster DNS pods on UDP and TCP
   53 (`dig` from a pod with the same labels). Then the specific egress and ingress allows.

</details>

## The challenge

[challenge/README.md](challenge/README.md): a vague ticket, a namespace with several
stacked faults, and a security requirement that has to survive the fix.

## Further reading

- *Core Kubernetes* (Vyas & Love), ch. 6 "Troubleshooting large-scale network errors".
- *Networking and Kubernetes* (Strong & Lancey), ch. 2 "Linux Networking" (conntrack,
  iptables) and ch. 5 "Kubernetes Networking Abstractions" (kube-proxy, Services).
- Debug Services: <https://kubernetes.io/docs/tasks/debug/debug-application/debug-service/>
- Debugging DNS resolution:
  <https://kubernetes.io/docs/tasks/administer-cluster/dns-debugging-resolution/>
- Ephemeral containers and `kubectl debug`:
  <https://kubernetes.io/docs/tasks/debug/debug-application/debug-running-pod/>
- Node debugging with kubectl: <https://kubernetes.io/docs/tasks/debug/debug-cluster/kubectl-node-debug/>
- Virtual IPs and service proxies (iptables, IPVS, nftables modes):
  <https://kubernetes.io/docs/reference/networking/virtual-ips/>
- NodeLocal DNSCache: <https://kubernetes.io/docs/tasks/administer-cluster/nodelocaldns/>
- netshoot: <https://github.com/nicolaka/netshoot>
- Cloud NAT ports and addresses: <https://cloud.google.com/nat/docs/ports-and-addresses>
- NAT gateway troubleshooting (port allocation):
  <https://docs.aws.amazon.com/vpc/latest/userguide/nat-gateway-troubleshooting.html>
