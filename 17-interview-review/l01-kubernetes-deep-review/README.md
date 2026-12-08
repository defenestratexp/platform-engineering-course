# l01 Kubernetes deep review: the answers that separate senior from staff

By the end you can walk a request from `kubectl apply` to a running container naming every
component that touches it, predict what the scheduler does in the awkward cases, trace a
packet from one Pod to a Service on another node, and say what breaks, and how widely,
when each piece of the system fails.

## Why it matters on a platform team

A senior engineer can fix the Pod in front of them. A staff engineer is the one people
call when the fix isn't obvious, when a change will touch four hundred services, or when
someone has to say in a design review "that admission webhook will lock the cluster if its
Pods die". The questions in this lesson are the ones that come up in those moments, and in
interviews for those roles. They are rarely "what is a Pod"; they are "what happens if".

## Concepts

### What a staff answer sounds like

Interviewers and design reviewers listen for the same things:

1. **Mechanism, not vocabulary.** "The kubelet restarts it" is senior. "The kubelet's
   probe worker fails three times, the kubelet kills the container through the CRI, and the
   restart back-off doubles each time up to five minutes" is the level of detail that lets
   you predict behaviour you have never seen.
2. **Order.** Which component acts first, and what does the next one wait for?
3. **Failure and blast radius.** For each component: what if it is slow, down, or wrong?
   Who notices, how fast, and how many teams are affected?
4. **The production answer.** Close with what you would do on a real platform: the
   guardrail, the alert, the default in the golden path.

A good shape for any open question: clarify, define the thing in one sentence, walk the
mechanism, name the limits, and finish with what you'd do in production.

### The request path, end to end

Take `kubectl apply -f deploy.yaml` for a new Deployment. Every step below is a separate
component, and each one is a place things go wrong.

1. **kubectl** reads the kubeconfig (cluster, user, context), computes the patch (client-
   or server-side apply) and sends HTTPS to the API server.
2. **Authentication.** The API server establishes *who* you are: a client certificate, a
   bearer token (ServiceAccount token, OIDC token from your identity provider), or a
   webhook. Failure: `401 Unauthorized`.
3. **Authorization.** RBAC (plus Node authorization for kubelets, and possibly a webhook)
   decides whether that identity may do that verb on that resource in that namespace.
   Failure: `403 Forbidden ... cannot create resource "deployments"`.
4. **Mutating admission.** Built-in plugins (defaulting ServiceAccounts, LimitRange
   defaults) and mutating webhooks change the object. Webhooks can be called more than once
   if a later one changes the object again.
5. **Schema validation**, then **validating admission**: built-in plugins (ResourceQuota,
   Pod Security Admission), ValidatingAdmissionPolicy (CEL, in-process) and validating
   webhooks. Validators see the object *after* every mutation. Failure: `admission webhook
   "..." denied the request`.
6. **Persist.** The API server writes the object to **etcd**; etcd commits only when a
   majority (quorum) of members have the write. The object gets a new `resourceVersion`.
7. **Watches fire.** Every client watching Deployments (the Deployment controller inside
   kube-controller-manager, plus any operator or GitOps tool) gets an event from the API
   server's watch cache. Nothing talks to etcd except the API server.
8. **Controllers cascade.** The Deployment controller creates a ReplicaSet. The ReplicaSet
   controller creates Pods. **Each of those creates is a full API request**, through
   authentication, authorization (as the controller's own identity) and admission again.
   This is why a quota or Pod Security rejection shows up as `FailedCreate` on the
   ReplicaSet, not on any Pod: the Pod never existed.
9. **Scheduling.** The scheduler watches for Pods with no `nodeName`. It **filters** nodes
   (resources by *requests*, taints vs tolerations, node selectors and affinity, volume
   topology, ports) and **scores** the survivors (spread, balance, affinity preferences),
   then writes a Binding. Failure: the Pod stays `Pending` with a `FailedScheduling` event
   that lists why each node was rejected.
10. **The kubelet** on that node sees a Pod bound to it, runs its own admission (enough
    resources, etc.), and asks the **container runtime** over **CRI** to create a Pod
    sandbox.
11. **CNI.** The runtime creates the sandbox's network namespace and calls the **CNI**
    plugin (`ADD`), which creates the interface, assigns an IP through IPAM, and programs
    routes. Failure: `FailedCreatePodSandBox`, Pod stuck in `ContainerCreating`.
12. **CSI.** If the Pod has a PersistentVolumeClaim, the volume must already be provisioned
    (by the external provisioner, possibly only now because of `WaitForFirstConsumer`),
    attached to the node (attach/detach controller and the CSI controller plugin) and
    mounted (kubelet and the CSI node plugin). Failure: `FailedAttachVolume`,
    `FailedMount`, Pod stuck in `ContainerCreating`.
13. **Images and containers.** The runtime pulls images (`ErrImagePull`, then
    `ImagePullBackOff`), runs init containers in order, then starts the app containers and
    native sidecars.
14. **Status flows back.** The kubelet runs probes and reports container states and Pod
    conditions to the API server. When the readiness probe passes, the EndpointSlice
    controller marks the Pod's endpoint ready, and kube-proxy (or the eBPF dataplane) on
    every node updates its rules so Service traffic can reach it.

Memorise the *order* and the *failure text* at each step. Given any symptom, you can then
say which step it came from.

### Scheduling edge cases

The scheduler's mental model has three rules that explain most surprises:

- **It schedules on requests, never on usage.** A node at 20% real memory use can still be
  "Insufficient memory" if the requests of the Pods already on it add up to its
  allocatable. And a Pod with no requests can land on a node that is actually saturated.
- **Hard rules deadlock; soft rules don't.** `requiredDuringScheduling` pod anti-affinity on
  `kubernetes.io/hostname` with three nodes and three replicas works, until a rolling
  update needs a fourth (surge) Pod: it stays Pending and the rollout stalls. Topology
  spread constraints with a `maxSkew`, or `preferred` anti-affinity, degrade gracefully.
- **"IgnoredDuringExecution" is literal.** Changing a node's labels or adding a
  `NoSchedule` taint never moves a running Pod. Only `NoExecute` taints evict (after any
  `tolerationSeconds`), and the normal way to empty a node is cordon and drain.

More cases worth being able to reason through out loud:

- **Topology spread with a full domain.** With `maxSkew: 1` and `DoNotSchedule`, the skew is
  "count in this domain after placement minus the smallest count in any domain". If the
  only domain that keeps the skew legal has no room, the Pod waits, even though other
  domains have capacity.
- **Taints repel; they don't attract.** A toleration *permits* a Pod onto a tainted node.
  Dedicated pools need both a taint (keep others off) and a node selector or affinity (pull
  the right Pods on).
- **Volume topology.** A zonal disk can only attach in its zone. A Pod whose PV lives in
  zone A can't run in zone B, so losing zone A strands it until you restore the data
  elsewhere.
- **Preemption.** A Pending Pod with a higher priority can evict lower-priority Pods.
  The scheduler tries to pick victims whose PodDisruptionBudgets allow it, but if there is
  no other way it will preempt in violation of a PDB.
- **Quota vs scheduler.** ResourceQuota rejects at admission (the Pod never exists; look at
  the ReplicaSet's events). The scheduler leaves a Pod Pending (the Pod exists; look at its
  events). Different symptom, different place to look.

### The packet walk

Pod A on node 1 runs `curl http://api.shop:8080/`. The Service `api` in namespace `shop` has
one ready backend, Pod B, on node 2. What happens:

1. **Name resolution.** The resolver reads `/etc/resolv.conf`, which the kubelet wrote:
   `nameserver` is the cluster DNS Service IP, the search list is
   `<ns>.svc.cluster.local svc.cluster.local cluster.local`, and `options ndots:5`.
   `api.shop` has one dot, fewer than five, so the search domains are tried first:
   `api.shop.<ns>.svc.cluster.local` (NXDOMAIN), then `api.shop.svc.cluster.local` (found).
2. **CoreDNS** answers from its `kubernetes` plugin with the Service's **ClusterIP**. (A
   headless Service would return Pod IPs instead.)
3. **Connect.** Pod A sends a SYN to `ClusterIP:8080`. The packet leaves A's network
   namespace through its veth pair into node 1's namespace.
4. **DNAT.** kube-proxy has programmed iptables, IPVS or nftables rules (or an eBPF program
   does the same job) that rewrite the destination to one ready endpoint, Pod B's IP and its
   `targetPort`. The choice is made **per connection**, not per request. Conntrack remembers
   it so replies are un-NATed.
5. **Cross-node routing.** The CNI makes Pod B's IP reachable from node 1: either natively
   routed (VPC routes, alias IPs, BGP) or encapsulated (VXLAN or Geneve) between node IPs. The
   source stays Pod A's IP; Pod-to-Pod traffic is not NATed.
6. **Delivery.** Node 2 routes the packet down Pod B's veth. If a NetworkPolicy selects Pod
   B for ingress, the CNI checks it here; on egress, it checked Pod A's policies on node 1.
7. **Reply.** Pod B answers Pod A's IP; node 1's conntrack reverses the DNAT so A sees the
   reply from the ClusterIP.

Failures map onto steps: NXDOMAIN or timeouts in step 1-2 (DNS, or an egress policy that
forgot port 53); `connection refused` in step 4-6 (endpoint exists but nothing listens on
`targetPort`); hangs in step 5 (MTU too large for an overlay, or a policy dropping
silently); no endpoints at all (selector mismatch, or no Pod ready).

### Failure modes and blast radius

For every component, know what it *does* when it is down, because "down" rarely means
"everything stops".

| Component down | What still works | What breaks | Blast radius |
|---|---|---|---|
| etcd loses quorum | running Pods keep running, Services keep routing | every write: no scheduling, scaling, healing, deploys | whole cluster |
| all API servers | running Pods, existing kube-proxy rules | kubectl, controllers, kubelet status, new Pods | whole cluster |
| scheduler | everything running | new Pods stay Pending | whole cluster, slowly |
| controller-manager | running Pods | no ReplicaSet healing, no node eviction, no endpoint updates | whole cluster, slowly |
| a webhook with `failurePolicy: Fail` | objects it doesn't match | creates/updates of matching objects | every namespace it matches |
| CoreDNS | traffic to IPs, existing connections | every new name lookup | every workload that resolves names |
| one node's kubelet | Pods on it keep running for a while | status, probes, restarts on that node; after the node-lifecycle timeout its Pods are evicted | one node |
| CNI agent on a node | existing Pods' networking (usually) | new Pods on that node can't get an IP | one node |

Two patterns to recognise because they are the ones that turn a small fault into a large
outage:

- **Self-referencing dependencies.** A webhook whose own Pods are matched by the webhook; a
  CoreDNS Deployment that needs DNS to pull its image; a GitOps controller that deploys its
  own configuration. When they fail, they can't come back without a human. Exclude the
  webhook's own namespace (`namespaceSelector`), keep a break-glass path.
- **Correlated restarts.** A liveness probe that checks a database restarts *every* replica
  when the database blips, turning a dependency hiccup into a total outage. Liveness checks
  "is this process wedged"; dependency checks belong, if anywhere, in readiness.

### Signals that are easy to misread

- **Exit code 137** is SIGKILL (128 + 9). It is an OOM kill only if the reason says
  `OOMKilled`; a liveness-probe kill or the end of the grace period also gives 137.
- **CPU limits throttle; they never kill.** The evidence is rising
  `container_cpu_cfs_throttled_periods_total`, not an event.
- **Node-pressure eviction is not an OOM kill.** The kubelet evicts under memory, disk or
  PID pressure (never CPU), ranking first Pods whose usage exceeds their requests, then
  by priority, then by how far over their requests they are. A Burstable Pod far over its
  request can go before a BestEffort Pod barely over zero.
- **Secrets and ConfigMaps as environment variables never update** in a running container.
  Volume mounts update after a sync delay, except through `subPath`.
- **A Deployment rollout that stalls is the safety net working**: new Pods that never become
  Ready stop it. After `progressDeadlineSeconds` the `Progressing` condition goes False; it
  does not roll back by itself.

## Try it

You need the k3d cluster (`k3d cluster create practice --agents 1`).

```bash
kubectl --context k3d-practice create namespace review-try
# 1. Watch the request path: verbose kubectl shows the HTTP calls.
kubectl --context k3d-practice -n review-try create deployment web --image=busybox:1.36.1 -v=6 -- sleep 3600 2>&1 | grep -E 'POST|GET' | head
# 2. Watch the cascade: Deployment -> ReplicaSet -> Pod, each a separate object and event.
kubectl --context k3d-practice -n review-try get events --sort-by=.lastTimestamp
# 3. Admission rejection lands on the ReplicaSet, not a Pod:
kubectl --context k3d-practice -n review-try create quota tiny --hard=pods=1
kubectl --context k3d-practice -n review-try scale deployment web --replicas=3
kubectl --context k3d-practice -n review-try get events --field-selector reason=FailedCreate
# 4. The scheduler on requests, not usage:
kubectl --context k3d-practice -n review-try delete quota tiny
kubectl --context k3d-practice -n review-try run big --image=busybox:1.36.1 --overrides='{"spec":{"containers":[{"name":"big","image":"busybox:1.36.1","command":["sleep","3600"],"resources":{"requests":{"memory":"500Gi"}}}]}}'
kubectl --context k3d-practice -n review-try describe pod big | grep -A2 FailedScheduling
# 5. ndots in action: see the search list the kubelet wrote.
kubectl --context k3d-practice -n review-try exec deploy/web -- cat /etc/resolv.conf
kubectl --context k3d-practice delete namespace review-try
```

Expect: `POST .../deployments 201`; events for the ReplicaSet and Pod in order; a
`FailedCreate ... exceeded quota` on the ReplicaSet; `0/2 nodes are available: 2
Insufficient memory`; a resolv.conf with three search domains and `ndots:5`.

## Common mistakes

- **Saying the kubelet talks to etcd.** Only the API server does. Everything else watches
  the API server.
- **Explaining Pending with usage graphs.** `kubectl top` shows usage; the scheduler sees
  requests. Compare `kubectl describe node` "Allocated resources" instead.
- **Treating PDBs as rollout protection.** PDBs guard *voluntary evictions* (drain, autoscaler
  scale-down, node upgrades). A Deployment's own rollout is governed by `maxUnavailable`.
- **Calling CrashLoopBackOff a phase.** It's a container waiting reason; the Pod phase is
  usually `Running`.
- **`kubectl rollout undo` on a GitOps-managed app.** The GitOps controller re-applies the
  bad version on its next sync. Roll back in Git.
- **"DNS load-balances the Service."** A ClusterIP name resolves to one IP; kube-proxy
  spreads connections. Only headless Services return many A records.

## Check yourself

1. A validating webhook with `failurePolicy: Fail` matches Pods in every namespace,
   including its own. Its only node dies. What happens next, and what should the webhook
   configuration have done?
2. Three replicas with required anti-affinity on hostname run on three nodes. You change
   the image. What do you see, and what are two ways to fix the design?
3. An app behind a ClusterIP Service gets `connection refused`, but `kubectl get
   endpointslices` shows three ready endpoints. Where is the fault most likely?
4. etcd loses quorum during a traffic spike. Does the HPA scale the frontend?
5. Why can a Burstable Pod be evicted before a BestEffort Pod under memory pressure?

<details>
<summary>Answers</summary>

1. The replacement webhook Pods are themselves Pods in a matched namespace, so their
   creation calls the webhook, which has no backends, and is rejected. Nothing matched by
   the webhook can be created until someone edits or deletes the webhook configuration.
   Exclude the webhook's own namespace (and usually `kube-system`) with a
   `namespaceSelector`, run more than one replica spread across nodes, and alert on webhook
   errors and latency.
2. The surge Pod has no node it may use, so it stays Pending and the rollout stalls (with
   `maxUnavailable: 0` it never progresses; otherwise it may drop an old Pod first). Use
   topology spread constraints with `maxSkew: 1`, or `preferred` anti-affinity, or a
   rollout strategy that removes before it adds.
3. Between the endpoint and the container: `targetPort` doesn't match the port the
   container listens on, or the app listens on `127.0.0.1` instead of all interfaces.
   Readiness passing on a different port than the Service targets produces exactly this.
4. No. The HPA controller can compute a new replica count but can't write it; nothing can
   be written without quorum. Running Pods keep serving at the current size.
5. Eviction ranks first by whether usage exceeds requests, then by priority, then by how
   far usage exceeds requests. A Burstable Pod 500 MiB over its request outranks a
   BestEffort Pod 50 MiB over its (zero) request.

</details>

## Further reading

- *Cracking the Kubernetes Interview* (Vedmich, Dovnar): ch 2 (components, the Pod creation
  flow, what only the API server does), ch 3 (Pod lifecycle, probes, rollout strategies),
  ch 6 (the network model, CNI, cluster DNS and `ndots`), ch 7 (Services, kube-proxy modes,
  traffic policies, Ingress and Gateway API), ch 13 (etcd quorum, placement tools, PDBs),
  ch 16 (troubleshooting scenarios by symptom), ch 17 (answer patterns for troubleshooting
  questions), ch 18 (evictions vs OOM kills, Pod floods and the control plane).
- Kubernetes docs: [Controlling access to the API](https://kubernetes.io/docs/concepts/security/controlling-access/),
  [Dynamic admission control](https://kubernetes.io/docs/reference/access-authn-authz/extensible-admission-controllers/),
  [Scheduling framework](https://kubernetes.io/docs/concepts/scheduling-eviction/scheduling-framework/),
  [Pod topology spread constraints](https://kubernetes.io/docs/concepts/scheduling-eviction/topology-spread-constraints/),
  [Node-pressure eviction](https://kubernetes.io/docs/concepts/scheduling-eviction/node-pressure-eviction/),
  [DNS for Services and Pods](https://kubernetes.io/docs/concepts/services-networking/dns-pod-service/),
  [Operating etcd clusters](https://kubernetes.io/docs/tasks/administer-cluster/configure-upgrade-etcd/).
- Course lessons this review draws on: [05/l04](../../05-kubernetes-core/l04-control-plane/),
  [05/l05](../../05-kubernetes-core/l05-etcd-watches/),
  [06/l03](../../06-kubernetes-networking/l03-services-kube-proxy/),
  [06/l04](../../06-kubernetes-networking/l04-cluster-dns/),
  [07/l02](../../07-kubernetes-production/l02-admission-and-policy/).
