# l04 Cluster DNS

By the end you can read a pod's `/etc/resolv.conf` and predict exactly which DNS questions a
lookup will send, name every record cluster DNS publishes, give StatefulSet pods stable names,
and cut wasted lookups with `ndots`, fully qualified names or a per-pod `dnsConfig`.

## Why it matters on a platform team

"It's always DNS" is a joke because it's often true. In Kubernetes, DNS is on the path of
almost every connection, and its defaults are tuned for convenience, not cost: one lookup of
an external name from a pod can turn into four or more questions, most of them answered
NXDOMAIN. Multiply by hundreds of services and the cluster DNS becomes a bottleneck, adds
latency to every call, and is first to fall over. Knowing the resolver rules lets you fix it
per workload, without touching the shared DNS servers.

## Concepts

### Cluster DNS and CoreDNS

Kubernetes requires a cluster DNS service that publishes names for Services and pods. The
usual implementation is **CoreDNS**, running as a Deployment in `kube-system` behind a Service
that is still called `kube-dns` for compatibility. (GKE runs kube-dns by default, or Cloud DNS
for GKE; EKS and k3s run CoreDNS.)

CoreDNS is a DNS server built from plugins, configured in a **Corefile** held in the `coredns`
ConfigMap. A typical server block:

```
.:53 {
    errors
    health
    ready
    kubernetes cluster.local in-addr.arpa ip6.arpa {
        pods insecure
        fallthrough in-addr.arpa ip6.arpa
    }
    prometheus :9153
    forward . /etc/resolv.conf
    cache 30
    loop
    reload
}
```

- `kubernetes` answers names under `cluster.local` (the cluster domain) from what it learns by
  watching Services and EndpointSlices through the API server.
- `forward . /etc/resolv.conf` sends every other name to the upstream resolvers. CoreDNS pods
  use `dnsPolicy: Default`, so their own resolv.conf is the node's, and CoreDNS never depends
  on itself.
- `cache 30` caches answers, including "no such name", for up to 30 seconds.
- `log` (not on by default) logs every query, `rewrite` changes names, `hosts` serves static
  entries, and `autopath` resolves the search path on the server side (below).

Changes to the Corefile apply live via `reload`, so a typo or a forwarding loop takes down DNS
for the whole cluster within a minute. Treat the cluster's Corefile as shared infrastructure:
change it through review, never as a quick fix for one app.

### The records

For a Service `web` in namespace `shop`, with the cluster domain `cluster.local`:

| Name | Record | Answer |
|---|---|---|
| `web.shop.svc.cluster.local` | A/AAAA | the ClusterIP |
| `web.shop.svc.cluster.local`, headless Service | A/AAAA | one record per **ready** pod IP |
| `_http._tcp.web.shop.svc.cluster.local` | SRV | port and target for each named port |
| `<pod>.<svc>.shop.svc.cluster.local` | A/AAAA | one pod's IP, for pods with `hostname` and `subdomain` set (StatefulSets do this) |
| `<ExternalName svc>.shop.svc.cluster.local` | CNAME | the external hostname |
| `10-42-1-7.shop.pod.cluster.local` | A | `10.42.1.7` (dashed-IP pod names; with `pods insecure`, CoreDNS doesn't check the pod exists) |

A **headless Service** (`clusterIP: None`) has no virtual IP. DNS returns the pod IPs, and the
client chooses. Only **ready** pods are published unless the Service sets
`publishNotReadyAddresses: true`. So when a headless name returns NXDOMAIN or no answers,
check readiness and the EndpointSlices before blaming DNS.

### StatefulSet pod names

A StatefulSet gives each replica a fixed name (`db-0`, `db-1`) and, through its **governing
Service**, a fixed DNS name. The link has three parts that must agree:

1. `statefulset.spec.serviceName: db` makes every pod carry `spec.hostname: db-N` and
   `spec.subdomain: db`.
2. A **headless** Service named exactly `db` must exist in the namespace, and its selector
   must match the pods.
3. Then `db-0.db.<ns>.svc.cluster.local` resolves to pod `db-0`'s IP, and keeps resolving to
   the new IP after the pod is rescheduled.

If the Service name and `serviceName` differ, nothing errors: the pods run, and the per-pod
names simply don't exist. `serviceName` is immutable on a StatefulSet, so you fix a mismatch by
creating the Service it expects, or by recreating the StatefulSet (`kubectl delete sts db
--cascade=orphan` keeps the pods while you do).

### The pod's resolver: resolv.conf, search and ndots

The kubelet writes each pod's `/etc/resolv.conf`. For an ordinary pod in namespace `shop`:

```
search shop.svc.cluster.local svc.cluster.local cluster.local
nameserver 10.43.0.10
options ndots:5
```

The C library's resolver (glibc or musl, inside the container) applies two rules:

- **A name ending in a dot is absolute.** `api.example.com.` is looked up exactly as written,
  once.
- Otherwise, **count the dots.** If the name has **fewer than `ndots`** dots, try it with each
  search domain appended, in order, and only then as written. If it has `ndots` or more dots,
  try it as written first, then the search domains.

`ndots:5` is the Kubernetes default so that short names like `web`, `web.shop` and
`web.shop.svc` all work. The price lands on external names. `api.example.com` has two dots,
fewer than five, so a pod in `shop` asks, in order:

```
api.example.com.shop.svc.cluster.local.   NXDOMAIN
api.example.com.svc.cluster.local.        NXDOMAIN
api.example.com.cluster.local.            NXDOMAIN
api.example.com.                          NOERROR
```

Four questions, three wasted, before the connection even starts. Most resolvers also ask for
both A and AAAA records, which doubles it. Ways to cut it, per workload:

- **Use a fully qualified name with a trailing dot** for external hosts: `api.example.com.`.
  One question. (Most HTTP clients accept it; some TLS libraries are picky about the dot in
  the server name, so test.)
- **Lower `ndots`** for that pod with `dnsConfig`. With `ndots:2`, `api.example.com` is tried
  as written first, while `web` and `web.shop` still use the search list.
- **Ask for one address family** in the client if it can't use IPv6 anyway.
- Cluster-wide options are **NodeLocal DNSCache** (below) and CoreDNS `autopath`, which answers
  the whole search walk on the first query at the cost of watching all pods.

### dnsPolicy and dnsConfig

`spec.dnsPolicy` decides where the pod's resolv.conf starts from:

| Policy | resolv.conf comes from |
|---|---|
| `ClusterFirst` (the default) | cluster DNS, the cluster search list, `ndots:5` |
| `Default` | the **node's** resolver settings (despite the name, not the default) |
| `ClusterFirstWithHostNet` | like ClusterFirst, for `hostNetwork: true` pods, which otherwise fall back to `Default` |
| `None` | nothing: everything comes from `dnsConfig` |

`spec.dnsConfig` (`nameservers`, `searches`, `options`) is **merged into** what the policy
produced: nameservers and search domains are *appended* (duplicates removed) and options
override by name. So `ClusterFirst` plus `dnsConfig.nameservers: [X]` gives a resolv.conf with
cluster DNS **first** and X second. glibc asks the first server and only moves on if it gets
no answer; NXDOMAIN counts as an answer. If you need a pod to use only your servers, use
`dnsPolicy: None` and spell out all three fields. Limits: at most 3 nameservers and 32 search
domains.

### NodeLocal DNSCache

At scale, two things hurt: the load on the CoreDNS pods, and UDP DNS through conntrack and
kube-proxy NAT (a well-known race in the conntrack code caused intermittent 5-second lookup
delays). **NodeLocal DNSCache** runs a caching DNS agent as a DaemonSet on every node,
listening on a link-local address (commonly `169.254.20.10`). Pods' resolv.conf points there
(through the kubelet's `--cluster-dns` setting), so most lookups are answered on the node,
cache misses go upstream over TCP, and no conntrack entries are made for pod DNS. GKE and EKS
both offer it as an add-on.

### Debugging DNS from inside the cluster

Debug from where the app is, not from your laptop: the answer depends on the pod's resolv.conf.

1. `kubectl exec POD -- cat /etc/resolv.conf`: which servers, which search list, which ndots.
   (No shell in the image? Use `kubectl debug -it POD --image=nicolaka/netshoot:v0.14
   --target=CONTAINER`, which joins the pod's namespaces, or a separate debug pod with the same
   `dnsPolicy`.)
2. `dig NAME` (absolute, one question) versus `dig +search NAME` (applies the search list the
   way the C library would; add `+showsearch` to see every attempt).
3. `dig @SERVER NAME` to ask one server directly: the cluster DNS ClusterIP, a CoreDNS pod IP,
   or a namespace resolver.
4. For headless or per-pod names: `kubectl get endpointslices` and pod readiness, and the pod's
   `spec.hostname` and `spec.subdomain`.
5. CoreDNS's own metrics (`coredns_dns_requests_total`, `coredns_dns_responses_total` by
   `rcode`) show NXDOMAIN-heavy clients at the cluster level.

## Try it

```bash
kubectl config use-context k3d-practice
kubectl create namespace m06-try
kubectl -n m06-try create deployment web --image=nginx:1.27-alpine
kubectl -n m06-try expose deployment web --port 80
kubectl -n m06-try run dbg --image=nicolaka/netshoot:v0.14 -- sleep 100000
kubectl -n m06-try wait --for=condition=Ready pod/dbg
```

**1. The resolver settings and the cluster's Corefile (read only).**

```bash
kubectl -n m06-try exec dbg -- cat /etc/resolv.conf
kubectl -n kube-system get svc kube-dns
kubectl -n kube-system get configmap coredns -o jsonpath='{.data.Corefile}'
```

**2. Names and the search list.**

```bash
kubectl -n m06-try exec dbg -- dig +short web.m06-try.svc.cluster.local
kubectl -n m06-try exec dbg -- dig +short web                       # absolute "web.": nothing
kubectl -n m06-try exec dbg -- dig +short +search web               # search list applied: the ClusterIP
kubectl -n m06-try exec dbg -- dig +search +showsearch example.com | grep -E 'status|^;example'
```

The last command shows each search-domain attempt before the real one, every one an NXDOMAIN.

**3. Headless and per-pod names.**

```bash
cat <<'EOF' | kubectl -n m06-try apply -f -
apiVersion: v1
kind: Service
metadata: {name: db}
spec:
  clusterIP: None
  selector: {app: db}
  ports: [{port: 80}]
---
apiVersion: apps/v1
kind: StatefulSet
metadata: {name: db}
spec:
  serviceName: db
  replicas: 2
  selector: {matchLabels: {app: db}}
  template:
    metadata: {labels: {app: db}}
    spec:
      containers:
        - {name: web, image: nginx:1.27-alpine}
EOF
kubectl -n m06-try rollout status sts/db
kubectl -n m06-try get pod db-0 -o jsonpath='{.spec.hostname} {.spec.subdomain}{"\n"}'
kubectl -n m06-try exec dbg -- dig +short db.m06-try.svc.cluster.local        # two pod IPs
kubectl -n m06-try exec dbg -- dig +short db-0.db.m06-try.svc.cluster.local   # one
kubectl -n m06-try get pods -l app=db -o wide
```

Delete `db-0`, wait for it to come back, and resolve `db-0.db...` again: same name, new IP.

**4. ndots and dnsConfig.** Start a pod that only searches its own namespace, with `ndots:2`:

```bash
cat <<'EOF' | kubectl -n m06-try apply -f -
apiVersion: v1
kind: Pod
metadata: {name: lean}
spec:
  dnsPolicy: ClusterFirst
  dnsConfig:
    options: [{name: ndots, value: "2"}]
  containers:
    - {name: dbg, image: nicolaka/netshoot:v0.14, command: ["sleep", "100000"]}
EOF
kubectl -n m06-try wait --for=condition=Ready pod/lean
kubectl -n m06-try exec lean -- cat /etc/resolv.conf               # ndots:2 replaced ndots:5
kubectl -n m06-try exec dbg -- dig +search +showsearch www.example.com | grep -c NXDOMAIN    # 3
kubectl -n m06-try exec lean -- dig +search +showsearch www.example.com | grep -c NXDOMAIN   # 0
kubectl -n m06-try exec lean -- dig +short +search web             # short names still work
```

`www.example.com` has two dots, so under `ndots:2` it is tried as written first and answered at
once. A one-dot name such as `example.com` would still walk the search list.

**Clean up:** `kubectl delete namespace m06-try`

## Common mistakes

- **Cross-namespace short names.** `web` from namespace `a` never finds `web` in namespace `b`.
  Use `web.b` or the full name. Error: `Name or service not known` / NXDOMAIN.
- **StatefulSet `serviceName` not matching the headless Service.** Pods run; per-pod names
  return NXDOMAIN. Compare `spec.subdomain` on a pod with the Service names.
- **Headless name with no ready pods.** NXDOMAIN or an empty answer: a readiness problem
  dressed up as DNS.
- **`dnsConfig.nameservers` with `ClusterFirst` and expecting only your server.** It is
  appended after cluster DNS.
- **`hostNetwork: true` without `ClusterFirstWithHostNet`.** The pod gets the node's resolver
  and can't resolve Service names.
- **Editing the cluster Corefile for one app.** A mistake breaks every pod's DNS, and the
  change is lost at the next upgrade or managed-addon reconcile.
- **Caching gone stale.** CoreDNS caches NXDOMAIN too; a Service created seconds ago may not
  resolve for up to the cache TTL. Some runtimes (the JVM) cache answers on their own as well.

## AWS ↔ GCP

| Topic | EKS | GKE |
|---|---|---|
| Cluster DNS | CoreDNS (managed add-on) | kube-dns by default; Cloud DNS for GKE as a managed option |
| Changing upstreams or stub zones | CoreDNS Corefile (`forward` blocks) | `kube-dns` ConfigMap `stubDomains`/`upstreamNameservers`, or Cloud DNS private zones and response policies |
| Node-local cache | NodeLocal DNSCache, self-installed | NodeLocal DNSCache add-on |
| Names outside the cluster | Route 53 private hosted zones, resolver rules | Cloud DNS private zones, peering zones |

## Check yourself

1. A pod in namespace `pay` resolves `ledger.internal.example.com` with the default settings.
   How many questions does it send for A records, and which?
2. Name two ways to make that lookup cost one question, changing only the pod or its config.
3. `db-0.db.data.svc.cluster.local` returns NXDOMAIN, the pod is Running and Ready, and
   Service `db` exists and is headless. What do you check next?
4. A pod has `dnsPolicy: ClusterFirst` and `dnsConfig.nameservers: ["10.0.0.53"]`. Which server
   answers its lookups, and why?
5. Why does CoreDNS itself run with `dnsPolicy: Default`?
6. What two problems does NodeLocal DNSCache address?

<details>
<summary>Answers</summary>

1. Four: the name has three dots, fewer than five, so it tries
   `ledger.internal.example.com.pay.svc.cluster.local`, `...svc.cluster.local`,
   `...cluster.local`, then `ledger.internal.example.com.` (double it if AAAA is asked too).
2. Use the name with a trailing dot, or set `dnsConfig.options` `ndots` to 3 or less (with
   `ndots:3`, a three-dot name is tried as written first). `dnsPolicy: None` with your own
   settings also works.
3. The pod's `spec.subdomain` (it must be `db`, which comes from the StatefulSet's
   `serviceName`) and the Service's selector matching the pod. Then the EndpointSlice for `db`.
4. The cluster DNS: dnsConfig nameservers are appended after the policy's, and the resolver
   asks the first one; NXDOMAIN is an answer, so it doesn't move on.
5. So its upstream is the node's resolver. If it pointed at the cluster DNS it would forward
   external names to itself.
6. Load and latency on the central CoreDNS pods (most answers come from a per-node cache), and
   the conntrack/NAT problems of UDP DNS through a Service IP (pods talk to a local address;
   misses go upstream over TCP).

</details>

## Further reading

- *Core Kubernetes* (Vyas & Love), ch. 10 "DNS in Kubernetes".
- *Networking and Kubernetes* (Strong & Lancey), ch. 4 (the DNS section) and ch. 5 (headless
  Services and StatefulSets).
- DNS for Services and Pods: <https://kubernetes.io/docs/concepts/services-networking/dns-pod-service/>
- Debugging DNS resolution: <https://kubernetes.io/docs/tasks/administer-cluster/dns-debugging-resolution/>
- Customizing DNS (CoreDNS Corefile): <https://kubernetes.io/docs/tasks/administer-cluster/dns-custom-nameservers/>
- NodeLocal DNSCache: <https://kubernetes.io/docs/tasks/administer-cluster/nodelocaldns/>
- StatefulSet stable network identity:
  <https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/#stable-network-id>
- CoreDNS plugins: <https://coredns.io/plugins/>
- `man 5 resolv.conf` (`search`, `ndots`), `man 1 dig` (`+search`, `+showsearch`).
- Related drill: [i3](../drills/i3-dns-ndots-latency/) (every external call does three lookups).
