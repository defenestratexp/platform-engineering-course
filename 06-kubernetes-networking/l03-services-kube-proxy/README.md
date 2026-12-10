# l03 Services, kube-proxy and EndpointSlices

By the end you can pick the right Service type, follow a request from a ClusterIP or
NodePort through the node's NAT rules to a pod, explain when the client's address survives
and when it doesn't, and find why a Service has no working endpoints.

## Why it matters on a platform team

Almost every request inside a cluster goes through a Service. When one breaks, the symptom
is usually vague ("timeouts to payments", "the audit log shows the wrong IP"), and the cause is
one of a small set: no endpoints, endpoints that aren't ready, a port that points nowhere,
or a traffic policy that drops or rewrites traffic. Knowing how kube-proxy turns a Service into
kernel rules lets you check each one directly instead of guessing.

## Concepts

### What a Service is

A **Service** gives a changing set of pods one stable name and one stable virtual IP. It has
three parts:

- a **selector**: which pods belong to it (labels, as in f07);
- **ports**: each with a `port` (what clients connect to on the Service), a `targetPort`
  (where the pod listens: a number, or the **name** of a container port) and a protocol;
- a **type**, which decides how far outside the cluster it reaches.

The Service object itself carries no traffic. Three other components act on it: the
EndpointSlice controller works out the backends, kube-proxy (or a replacement) programs each
node, and cluster DNS publishes the name (l04).

### Service types

| Type | What you get | Typical use |
|---|---|---|
| `ClusterIP` (default) | a virtual IP from the Service range, reachable only inside the cluster | service-to-service calls |
| `NodePort` | a ClusterIP **plus** one port (30000-32767 by default) opened on **every** node | a building block for load balancers; quick external access in labs |
| `LoadBalancer` | a NodePort **plus** an external load balancer provisioned by the cloud controller (or MetalLB, or k3s's built-in ServiceLB) | exposing TCP/UDP to the outside |
| `ExternalName` | no IP and no proxying at all: DNS returns a CNAME to another hostname | a cluster-local alias for an outside service |
| headless (`clusterIP: None`) | not a type but a ClusterIP Service without the IP: DNS returns the pod IPs directly | StatefulSets, client-side load balancing (l04) |

The first three stack: a LoadBalancer Service has a node port and a ClusterIP too. Each
LoadBalancer Service usually costs one cloud load balancer, which is why HTTP traffic
normally enters through Ingress or Gateway instead (l05).

### EndpointSlices: who is behind the Service

The **EndpointSlice controller** watches Services and pods. For each Service with a selector
it writes **EndpointSlice** objects listing the matching pods' IPs and the resolved port
numbers, plus conditions for each endpoint:

- `ready`: the pod is Ready, so it should get new traffic;
- `serving`: like ready, but also true while a pod is terminating (if it still passes
  readiness), so proxies can drain gracefully;
- `terminating`: the pod is shutting down.

Slices hold up to 100 endpoints each by default. A Service with 1,000 pods has ten slices, and
a single pod change only rewrites one of them. The older `Endpoints` object (one per Service,
all addresses in it) is deprecated; read slices:

```bash
kubectl get endpointslices -l kubernetes.io/service-name=web -o wide
```

Three things decide whether a pod shows up as a ready endpoint for a port:

1. **The selector matches its labels.** No match: no endpoint, and nothing complains.
2. **The port resolves.** A numeric `targetPort` always resolves. A **named** `targetPort` is
   looked up in each pod's container ports. If no pod defines that name, the slice still lists
   the pod addresses but with **no port** (`kubectl get endpointslices` shows `PORTS <unset>`),
   and kube-proxy treats the Service port as having no endpoints.
3. **The pod is Ready.** That means every container's readiness probe passes **and** every
   **readiness gate** is true. A readiness gate (`spec.readinessGates`) is an extra pod
   condition that some outside controller must set. Cloud load balancer controllers use them
   so a pod only gets traffic once the load balancer has registered it. Copy a manifest with
   a gate to a cluster where no controller sets that condition, and the pods are Running but
   never Ready.

### kube-proxy: turning Services into kernel rules

**kube-proxy** runs on every node, watches Services and EndpointSlices, and programs the
node's kernel so that traffic to a Service reaches a ready endpoint. It doesn't carry traffic
itself. Modes:

- **iptables** (the long-time default, and what k3s uses): NAT rules in the `nat` table.
  Matching is a linear walk of the rules, and every change rewrites them, which gets slow
  with many thousands of Services.
- **IPVS**: uses the kernel's built-in L4 load balancer with hash tables and real scheduling
  algorithms. Now deprecated upstream in favour of nftables.
- **nftables** (GA in Kubernetes 1.33): native nftables rules with map lookups, so it scales
  much better than iptables mode. The recommended mode on new clusters with recent kernels.
- **Replacements**: Cilium (and GKE Dataplane V2) implement Services with eBPF programs and
  run no kube-proxy at all. There are no `KUBE-*` chains to read; you use `cilium service list`
  and similar.

### How a ClusterIP is DNAT'ed (iptables mode)

The ClusterIP exists on no interface; it is only a match in the NAT rules. You can't ping it
(nothing answers ICMP), but TCP to its port works. A packet from a pod to `10.43.10.20:80`:

1. **PREROUTING** (or OUTPUT, for traffic from the node itself) jumps to `KUBE-SERVICES`.
2. `KUBE-SERVICES` has one rule per Service port: "destination `10.43.10.20`, tcp port 80:
   jump to `KUBE-SVC-<hash>`". Rule comments name it, e.g. `"shop/web:http cluster IP"`.
3. `KUBE-SVC-<hash>` picks a backend. With three endpoints it has three rules:
   `-m statistic --mode random --probability 0.333` → `KUBE-SEP-A`, then
   `--probability 0.5` → `KUBE-SEP-B`, then unconditionally `KUBE-SEP-C`. Each rule only sees
   what the earlier ones didn't take, so each backend gets one third overall.
4. `KUBE-SEP-<hash>` (service endpoint) does `DNAT --to-destination 10.42.1.7:8080`.
5. Routing now sees a pod IP and sends the packet there (via the bridge or the overlay, l02).
6. Conntrack remembers the translation, so the rest of the connection and the replies follow
   the same path, rewritten back.

Some traffic also gets **masqueraded** (source NAT to the node's address) on the way out
through `KUBE-MARK-MASQ` and `KUBE-POSTROUTING`: traffic from outside the pod range to a
ClusterIP, a pod that reaches *itself* through its own Service ("hairpin"), and node-port
traffic under the `Cluster` policy (below). Pod-to-ClusterIP traffic is normally **not**
masqueraded, so the backend sees the calling pod's IP.

If a Service has **no ready endpoints**, kube-proxy installs a rule that **rejects**
connections to it, so callers get `Connection refused` immediately rather than a timeout.

Load balancing is per **connection**, not per request. A gRPC or HTTP/2 client opens one
long-lived connection and stays on the pod it first got, so new replicas sit idle until
clients reconnect.

### Session affinity

`spec.sessionAffinity: ClientIP` sends all connections from one client IP to the same
backend for `sessionAffinityConfig.clientIP.timeoutSeconds` (default 3 hours). It is
implemented in kube-proxy with the `recent` match in iptables mode. It only works if the
client IP survives to the node, and it is a weak substitute for stateless apps.

### NodePort, externalTrafficPolicy and the client's address

A node port is opened on every node. A request arriving at `node1:31000` is DNAT'ed to some
endpoint, and **`spec.externalTrafficPolicy`** decides which:

- **`Cluster`** (default): any ready endpoint in the cluster, possibly on another node. To make
  replies come back through node1 (which holds the conntrack entry), node1 also **SNATs** the
  packet to its own address. The app sees a node address, not the client's. Load spreads
  evenly over all pods.
- **`Local`**: only endpoints on the node that received the packet, and **no SNAT**, so the app
  sees the real client address and there is no second hop. The cost: a node without a ready
  local endpoint **drops** the traffic. Cloud load balancers avoid those nodes through a
  health check on `spec.healthCheckNodePort`, which answers 200 only where a local endpoint
  exists. Load also follows pod placement: a node with one pod gets the same share of
  load-balancer traffic as a node with five.

That trade-off is why cloud load balancers increasingly skip node ports entirely and send
traffic straight to pod IPs (GKE container-native load balancing with NEGs, the AWS Load
Balancer Controller's `ip` target type). The client address is then preserved without the
`Local` caveats, or carried in `X-Forwarded-For` by an L7 load balancer (drill k1 shows what
goes wrong when you trust that header blindly).

**`spec.internalTrafficPolicy: Local`** is the in-cluster counterpart: pods calling the
ClusterIP only reach endpoints on their own node. It suits node-local agents (a log or
metrics collector run as a DaemonSet). If the local endpoint is missing, the call fails; it
does not fall back.

### Topology-aware routing

In a multi-zone cluster, cross-zone traffic costs money and latency. With
`spec.trafficDistribution: PreferClose` (or the older `service.kubernetes.io/topology-mode:
Auto` annotation), the EndpointSlice controller adds **hints** to each endpoint saying which
zone should use it, and kube-proxy on a node prefers endpoints hinted for its own zone. The
controller only applies hints when every zone has enough endpoints for its share of capacity;
otherwise it falls back to cluster-wide routing. Check `kubectl get endpointslices -o yaml`
for `hints.forZones`.

## Try it

```bash
kubectl config use-context k3d-practice
kubectl create namespace m06-try
kubectl -n m06-try create deployment web --image=nginx:1.27-alpine --replicas=3
kubectl -n m06-try expose deployment web --port 80
kubectl -n m06-try rollout status deploy/web
kubectl -n m06-try run client --image=busybox:1.36.1 --restart=Never -- sleep 100000
kubectl -n m06-try wait --for=condition=Ready pod/client
```

**1. Endpoints and what feeds them.**

```bash
kubectl -n m06-try get svc web
kubectl -n m06-try get endpointslices -l kubernetes.io/service-name=web -o wide
kubectl -n m06-try get endpointslices -l kubernetes.io/service-name=web \
  -o jsonpath='{range .items[*].endpoints[*]}{.addresses[0]} ready={.conditions.ready} node={.nodeName}{"\n"}{end}'
```

**2. Walk the NAT rules on a node.**

```bash
NODE=k3d-practice-server-0
CIP=$(kubectl -n m06-try get svc web -o jsonpath='{.spec.clusterIP}')
docker exec $NODE iptables-save -t nat | grep "m06-try/web"
SVC=$(docker exec $NODE iptables-save -t nat | grep -- "-d $CIP/32" | grep -o 'KUBE-SVC-[A-Z0-9]*' | head -1)
docker exec $NODE iptables -t nat -S $SVC         # three rules: 0.333, 0.5, then the rest
```

Read the `KUBE-SEP` lines: each `DNAT --to-destination` is a pod IP from step 1.

**3. Scale and diff.**

```bash
docker exec $NODE iptables-save -t nat > /tmp/before.txt
kubectl -n m06-try scale deploy web --replicas=4 && kubectl -n m06-try rollout status deploy/web
sleep 2; docker exec $NODE iptables-save -t nat > /tmp/after.txt
diff /tmp/before.txt /tmp/after.txt | grep m06-try/web
```

The probabilities change to 0.25, 0.333, 0.5, and a new `KUBE-SEP` chain appears.

**4. A named targetPort that matches nothing.**

```bash
kubectl -n m06-try patch svc web --type=json -p '[{"op":"replace","path":"/spec/ports/0/targetPort","value":"www"}]'
kubectl -n m06-try get endpointslices -l kubernetes.io/service-name=web -o wide   # PORTS <unset>
kubectl -n m06-try exec client -- wget -qO- -T3 http://web/        # refused at once
docker exec $NODE iptables-save | grep "m06-try/web"               # a REJECT rule: "has no endpoints"
kubectl -n m06-try patch svc web --type=json -p '[{"op":"replace","path":"/spec/ports/0/targetPort","value":80}]'
```

**5. NodePort and the client's address.** Make it a NodePort Service and call it from a
container on the k3d Docker network, the way an outside client would:

```bash
kubectl -n m06-try patch svc web -p '{"spec":{"type":"NodePort"}}'
NP=$(kubectl -n m06-try get svc web -o jsonpath='{.spec.ports[0].nodePort}')
NIP=$(kubectl get node $NODE -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}')
docker run --rm --network k3d-practice busybox:1.36.1 wget -qO- -T3 http://$NIP:$NP/ >/dev/null
kubectl -n m06-try logs -l app=web --tail=5 --prefix | grep GET   # source: a node-side address (10.42.x.0)
docker exec $NODE iptables-save -t nat | grep "m06-try/web" | grep -E 'KUBE-EXT|NODEPORTS'
```

Switch to `Local` and repeat. The logged source becomes the client container's address (only
the pod on `$NODE` answers; call a node with no pod and the request times out):

```bash
kubectl -n m06-try patch svc web -p '{"spec":{"externalTrafficPolicy":"Local"}}'
docker run --rm --network k3d-practice busybox:1.36.1 sh -c "ip -4 -o addr show eth0; wget -qO- -T3 http://$NIP:$NP/ >/dev/null"
kubectl -n m06-try logs -l app=web --tail=5 --prefix | grep GET
```

**Clean up:** `kubectl delete namespace m06-try`

## Common mistakes

- **`targetPort` pointing nowhere.** A wrong number gives endpoints that refuse connections
  (`Connection refused` from the pod IP). A wrong *name* gives a slice with addresses but no
  port, so kube-proxy installs its REJECT rule (`Connection refused` from the ClusterIP).
- **Readiness gates nobody sets.** `kubectl get pods -o wide` shows `READINESS GATES 0/1`;
  the pods run but never receive traffic.
- **Expecting the client IP with `externalTrafficPolicy: Cluster`.** The app sees a node or
  bridge address. Allowlists, rate limits and audit logs based on it are wrong.
- **`Local` without spreading pods.** Nodes without a pod drop traffic; if the health check
  isn't wired up, some fraction of requests time out.
- **Pinning fixed `nodePort` numbers.** They must be unique cluster-wide; copied manifests
  collide.
- **Pinging a ClusterIP to test it.** Nothing answers ICMP. Test the TCP port.
- **gRPC load skew.** Per-connection balancing pins long-lived connections; fix with
  client-side balancing over a headless Service, max connection age, or an L7 proxy or mesh.

## AWS ↔ GCP

| Topic | EKS | GKE |
|---|---|---|
| Service dataplane | kube-proxy (iptables or IPVS; nftables on recent versions), or Cilium | kube-proxy iptables on older clusters; Dataplane V2 (eBPF, no kube-proxy) on newer ones |
| `type: LoadBalancer` | AWS Load Balancer Controller: NLB, targets instances (node ports) or pod IPs (`ip` target type) | passthrough Network Load Balancer; `networking.gke.io/load-balancer-type: "Internal"` for an internal one |
| Keeping the client IP | `externalTrafficPolicy: Local`, or `ip` targets with client IP preservation | `externalTrafficPolicy: Local`, or container-native load balancing (NEGs) to pod IPs |
| Readiness gates in the wild | the controller's `elbv2.k8s.aws/pod-readiness-gate-inject` namespace label | `cloud.google.com/load-balancer-neg-ready`, injected for NEG-backed Services |

## Check yourself

1. A Service resolves and has a ClusterIP, but every connection is refused immediately, and
   the node's rules show a `has no endpoints` REJECT for it. Name two causes.
2. A Service with four ready endpoints shows probabilities 0.25, 0.333 and 0.5 in its
   `KUBE-SVC` chain. Is that even? Why?
3. Pods are Running and their readiness probes pass, yet they never become Ready. What do you
   check?
4. You switch a NodePort Service to `externalTrafficPolicy: Local`. What do you gain, and what
   breaks if you do nothing else?
5. Why does a pod calling a ClusterIP usually keep its own source address, while an outside
   client calling a NodePort under `Cluster` policy doesn't?
6. When would you use `internalTrafficPolicy: Local`?

<details>
<summary>Answers</summary>

1. The selector matches no pods (the slice has no addresses), or a named `targetPort` that
   no pod's container ports define (addresses but `PORTS <unset>`). Pods that exist but aren't
   ready also leave the Service with no usable endpoints: they show up with `ready: false`.
2. Yes. Rules are tried in order and each only sees what the earlier rules let through:
   1/4 take the first, 1/3 of the remaining 3/4 = 1/4 take the second, and so on.
3. `spec.readinessGates` and the pod's conditions (`kubectl describe pod`, or the READINESS
   GATES column of `get pods -o wide`). A gate whose condition nobody sets keeps the pod
   unready.
4. The app sees the real client address and there is no extra hop. Nodes without a local ready
   endpoint drop traffic, so clients hitting those nodes time out unless a load balancer
   health-checks `healthCheckNodePort`, and load follows pod placement.
5. Pod-to-ClusterIP traffic is DNAT'ed only; the reply path back to the pod is symmetric
   through the same node. Under `Cluster` policy a node-port packet may be forwarded to a pod on
   another node, so the receiving node SNATs it to make the reply return through itself.
6. For node-local services, such as a DaemonSet agent that pods on the same node should always
   use, accepting that the call fails if the local agent is down.

</details>

## Further reading

- *Networking and Kubernetes* (Strong & Lancey), ch. 5 "Kubernetes Networking Abstractions"
  (and ch. 2 for the iptables mechanics).
- *Core Kubernetes* (Vyas & Love), ch. 5 and ch. 6 "Troubleshooting large-scale network errors".
- Services: <https://kubernetes.io/docs/concepts/services-networking/service/>
- Virtual IPs and service proxies (kube-proxy modes):
  <https://kubernetes.io/docs/reference/networking/virtual-ips/>
- EndpointSlices: <https://kubernetes.io/docs/concepts/services-networking/endpoint-slices/>
- Pod readiness gates:
  <https://kubernetes.io/docs/concepts/workloads/pods/pod-lifecycle/#pod-readiness-gate>
- Source IP behaviour per Service type:
  <https://kubernetes.io/docs/tutorials/services/source-ip/>
- Service internal traffic policy:
  <https://kubernetes.io/docs/concepts/services-networking/service-traffic-policy/>
- Topology-aware routing and traffic distribution:
  <https://kubernetes.io/docs/concepts/services-networking/topology-aware-routing/>
- Related drills: [k1](../drills/k1-lb-redirect-loop-client-ip/) (client IP behind a load
  balancer) and [k2](../drills/k2-lb-healthcheck-firewall/) (load balancer health checks).
