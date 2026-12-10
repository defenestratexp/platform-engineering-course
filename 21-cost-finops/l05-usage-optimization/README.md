# l05 Usage optimization: rightsizing, bin-packing, idle resources and the hidden lines

By the end you can rightsize workloads from utilization data without starving them, explain
how requests, node shapes and the cluster autoscaler decide how many nodes you pay for, find
idle and orphaned resources, and recognise the cost lines that grow without anyone deciding
they should: load balancers, disks, cross-zone traffic and log volume.

## Why it matters on a platform team

Usage is the half of the bill that teams own (l01), but the platform decides how cheap the
right thing is: the default requests in a template, whether the autoscaler can actually
remove nodes, whether a Service of type LoadBalancer is the easy path or the exception,
what log level ships by default. A platform team that publishes a rightsizing report every
month and changes none of its defaults will publish the same report next month. The
mechanics in this lesson are what you need to tell a team exactly what to change and why it
is safe.

## Concepts

### You pay for what you provision

A VM, a disk, a node pool, a load balancer bills for existing, not for doing useful work.
A Kubernetes request reserves node capacity whether or not the pod uses it. So the two
questions of usage optimisation are:

- **Should this exist at all?** (idle and orphaned resources)
- **Is it the right size and shape?** (rightsizing and packing)

Answering the first is cheap and low-risk; start there. Rightsizing needs data, owners and
care.

### Idle and orphaned resources

Common leftovers, roughly in order of how often they show up:

| Leftover | Why it happens | How to find it on GCP |
|---|---|---|
| **Unattached persistent disks** | a VM or node was deleted, a migration job finished, a PVC outlived its workload | disks with no `users`; the idle-disk recommender; PVCs not mounted by any pod |
| **Snapshots and images** | schedules without retention | snapshot age and count per disk |
| **Reserved static IPs** | reserved for a test, never released (unused addresses are billed) | addresses with status `RESERVED`; the idle-IP recommender |
| **Idle VMs and node pools** | a POC, a load test, a dev environment nobody turns off | CPU near zero for weeks; the idle-VM recommender |
| **Whole idle services** | replaced by something else, never decommissioned | zero requests in 30 days, in metrics or load balancer logs |
| **Load balancers** | one per Service of type LoadBalancer, each with its own forwarding rule | `kubectl get svc -A` with `TYPE=LoadBalancer`; forwarding rules in the project |

A useful heuristic from the FinOps literature: look for spend that is **flat and old**.
Healthy workloads change; a line item that has cost exactly the same every day for six months
is often something nobody uses.

Before deleting: find the owner (labels, l03), check when it was last attached or used,
snapshot disks you're unsure about (snapshots are much cheaper than the disk), and check
retention requirements. For a whole service, confirm with its owner that the zero traffic
is real (a quarterly job is idle for 89 days and essential on the 90th).

### Rightsizing from utilization

Rightsizing changes a resource's size to fit its real usage. The rules that keep it safe:

- **Use percentiles of sustained usage, not averages or peaks.** Two services can both
  average 20% CPU while one spikes to 90% for minutes at a time; sizing to the average
  starves it. Sizing to the absolute peak keeps the waste, because backups, deploys and
  restarts spike everything. A p95 or p99 over at least a week, covering the busy days, is
  the usual basis.
- **Size each resource separately.** CPU and memory usage rarely share a ratio. Memory is
  the dangerous one: below real usage the container is OOM-killed; CPU below usage only
  throttles.
- **Size for the replica count you'll run.** Total load divided by replicas: fewer, bigger
  pods or more, smaller ones, but the product must cover peak load with your redundancy
  rule (N+1, or "survive a zone").
- **Fix shape, not just size.** A memory-heavy service on a general-purpose machine type
  pays for CPU it doesn't use. GCP lets you choose memory-optimised, compute-optimised and
  custom machine types; on GKE, node pools (or Autopilot compute classes) of the right shape.
- **Leave headroom on purpose.** 10-30% above p95 is common. Write down why.
- **Change the code, not the runtime object.** If the Deployment comes from Terraform, Helm
  or GitOps, a `kubectl edit` is reverted on the next sync. The fix goes in the repo.
- **Test in non-production first, and give the owner a choice.** Offer two or three sizes
  with the trade-off, and let the team decide. One bad automated resize damages trust in
  every recommendation after it.

Where the data comes from on GCP: **Recommender** (Active Assist) produces machine-type,
idle-VM, idle-disk and idle-IP recommendations with estimated savings
(`gcloud recommender recommendations list --recommender=google.compute.instance.MachineTypeRecommender ...`);
GKE shows workload request recommendations from the **Vertical Pod Autoscaler**'s
recommender, and cost-optimisation insights per cluster; Cloud Monitoring has the raw
`container/cpu/core_usage_time` and `container/memory/used_bytes` metrics. In any cluster,
`kubectl top` (from metrics-server) gives you the current usage, but only the current
moment; percentiles need history (Prometheus, l12).

### Requests, nodes and bin-packing

What you pay for on GKE Standard is **nodes**. The number of nodes is decided by requests,
not usage:

1. The scheduler places a pod on a node only if the node's **allocatable** capacity (its size
   minus kubelet, OS and eviction reservations) minus the requests of pods already there fits
   the pod's requests.
2. If no node fits, the pod is Pending, and the **cluster autoscaler** adds a node from a
   pool whose shape would fit it.
3. The autoscaler removes a node only when every pod on it could be rescheduled elsewhere
   **and** the node's requested share has been below a threshold for a while. Pods that
   block removal: those with restrictive PodDisruptionBudgets, local storage, no controller,
   or the annotation `cluster-autoscaler.kubernetes.io/safe-to-evict: "false"`.

Consequences:

- **Over-requesting costs nodes**, even if real usage is tiny. Halving every request in a
  cluster can halve its node count.
- **Under-requesting** packs pods onto nodes that can't actually serve them: CPU throttling,
  memory pressure, evictions. It also hides cost (l03).
- **Shape mismatch strands capacity.** A pool of 4 vCPU / 16 GB nodes running pods that
  request 1 vCPU / 1 GB fills up on CPU with 12 GB of memory per node requested by nobody.
  Match node shapes to the pods' ratio, or let node auto-provisioning (or Autopilot) choose.
- **Fragmentation.** Lots of half-empty nodes that can't be drained because of one pod each.
  Look at requested vs allocatable per node.
- **Scaling pods down doesn't save money until nodes go.** Deleting half the replicas frees
  capacity; the bill drops when the autoscaler removes nodes.

GKE's autoscaling profile `optimize-utilization` scales down more aggressively than the
default `balanced`, at the price of more pod churn. On **Autopilot** there are no nodes to
pack (you pay per pod request), so over-requesting is the waste directly.

### Autoscaling, done so it saves money

- **HPA** (replicas from a metric) saves money only if it scales **down**: set a sensible
  `minReplicas` (not "the peak count, to be safe") and a metric that tracks real load. Note
  that HPA's CPU target is a percentage **of the request**: shrink the request and the same
  load reads as higher utilisation, so the HPA adds replicas. Rightsize and retune together.
- **VPA** adjusts requests from usage. Don't let HPA and VPA both act on CPU or memory for the
  same workload; they fight. Common pattern: VPA in recommendation mode, humans apply it.
- **Scale to zero** what is only needed sometimes: dev and preview environments off at night
  and at weekends (a 50-hour working week leaves an environment idle about 70% of the time),
  scheduled scale-down, or event-driven scaling (KEDA) for queue workers.

### The hidden lines

These rarely appear in architecture diagrams and regularly appear in "why is the bill up?"
tickets:

- **Load balancers.** Each Service of type LoadBalancer on GKE gets its own load balancer and
  forwarding rule, billed per hour plus data processed. Internal services should be
  `ClusterIP`; many external services can share one Gateway or Ingress.
- **Cross-zone and cross-region traffic.** Traffic between zones in a region is billed per
  GB; a chatty service in a regional cluster talking to a database replica in another zone
  pays on every call. Internet egress costs more, and Cloud NAT charges for data processed.
  Topology-aware routing and keeping chatty pairs in one zone help (at an availability cost:
  decide on purpose).
- **Log volume.** Cloud Logging bills ingestion per GiB beyond a free allotment per project,
  plus retention beyond the default. A service left at debug level can cost more in logs
  than in compute. Levers: log levels the platform can change without a deploy, exclusion
  filters on the `_Default` sink for noisy, low-value logs (health checks, debug), sampling,
  and routing bulky logs to cheaper storage. Metrics have the same problem with label
  cardinality (module 12).
- **Storage that only grows.** Buckets without lifecycle rules, snapshots without retention,
  BigQuery tables without partition expiry, persistent volumes sized for a migration and
  never shrunk.
- **Requests you can't see**: per-operation charges (object storage class A/B operations,
  KMS operations, API calls) that scale with traffic, not with resources.

### Measuring what you saved

Usage savings are **cost avoidance**: they don't appear as a line on the bill, and growth
elsewhere can hide them. Record each change as it's made (what, how much a month, when), and
report the cumulative total. "We removed $4,200 a month of idle disks in March" is credible;
"the bill only went up 3%" is not evidence of anything.

## Try it

Compare what pods request with what they use, in any namespace with running workloads:

```bash
kubectl --context k3d-practice top pods -A --sum | head -20
kubectl --context k3d-practice get pods -A \
  -o custom-columns='NS:.metadata.namespace,POD:.metadata.name,CPU_REQ:.spec.containers[*].resources.requests.cpu,MEM_REQ:.spec.containers[*].resources.requests.memory'
```

See how full each node is by requests (the autoscaler's view), not by usage:

```bash
kubectl --context k3d-practice describe nodes | grep -A 8 'Allocated resources'
```

Find the things that bill for existing:

```bash
kubectl --context k3d-practice get svc -A --field-selector spec.type=LoadBalancer
kubectl --context k3d-practice get pvc -A
```

A PVC that no pod mounts is the cluster's version of an unattached disk. To list the claims
that pods actually use:

```bash
kubectl --context k3d-practice get pods -A \
  -o jsonpath='{range .items[*]}{.metadata.namespace}{"/"}{range .spec.volumes[*]}{.persistentVolumeClaim.claimName}{" "}{end}{"\n"}{end}' | grep -v '/ *$'
```

And a rough log-volume estimate for one pod, in bytes over the last minute:

```bash
kubectl --context k3d-practice -n kube-system logs deploy/coredns --since=60s | wc -c
```

## Common mistakes

- **Rightsizing from an average**, then the service throttles or OOMs at peak.
- **Cutting memory below the working set.** CPU too low is slow; memory too low is a crash
  loop.
- **Fewer replicas without bigger pods.** The total request across replicas must still cover
  peak load.
- **Resizing at runtime** when the object is managed by Helm, Terraform or GitOps.
- **Deleting a volume because it's unattached** without checking what it holds and who owns
  it. Snapshot first.
- **Scaling pods down and expecting the bill to drop** while the autoscaler can't remove the
  nodes (PDBs, local storage, `safe-to-evict: "false"`).
- **Leaving HPA targets alone after rightsizing**: a smaller request makes the same load look
  busier and the HPA scales out.
- **A LoadBalancer Service for every internal API.**
- **Debug logging as a default**, or no way to change log level without a redeploy.
- **Counting "the bill went down" as savings.** Track avoided cost per change.

## AWS ↔ GCP

| Concern | GCP | AWS |
|---|---|---|
| Rightsizing and idle recommendations | Recommender (Active Assist): machine type, idle VM, idle disk, idle IP; GKE cost insights and VPA recommendations | Compute Optimizer (EC2, EBS, Lambda, ECS on Fargate); Trusted Advisor; Cost Optimization Hub |
| Node autoscaling | GKE cluster autoscaler (`balanced` or `optimize-utilization`), node auto-provisioning, Autopilot | Cluster Autoscaler, Karpenter (consolidation picks cheaper, right-sized nodes) |
| Pay per pod | GKE Autopilot | EKS on Fargate |
| Load balancer per Service | one passthrough load balancer and forwarding rule per LoadBalancer Service; Gateway or Ingress to share | an NLB (or CLB) per LoadBalancer Service; AWS Load Balancer Controller with ingress groups to share an ALB |
| Cross-zone traffic | inter-zone egress billed per GB | cross-AZ data transfer billed per GB in each direction |
| Log ingestion | Cloud Logging: per GiB beyond the free allotment, exclusion filters on sinks | CloudWatch Logs: per GB ingested; Infrequent Access log class; subscription filters |
| Orphaned disks and addresses | unattached persistent disks; reserved static IPs | unattached EBS volumes; idle Elastic IPs and public IPv4 charges |

## Check yourself

1. A service averages 15% CPU of its request with a p99 of 85%. Why is halving its CPU
   request risky, and what data would you want before changing it?
2. You cut a deployment from 6 replicas to 3 to save money. What else must change, and how
   do you check it?
3. A team scaled its deployment down from 20 replicas to 5 last week, and the node count
   didn't change. Give three things that can stop the autoscaler removing nodes.
4. After a rightsizing change, a deployment's HPA scaled from 4 to 9 replicas with no change
   in traffic. Why?
5. Name three costs in a GKE namespace that `kubectl top` will never show you.
6. You find a 2 TB persistent disk unattached for 90 days. What do you check before deleting
   it, and how do you make the deletion reversible for a while?

<details>
<summary>Answers</summary>

1. The average hides the spikes: at p99 it already uses 85% of today's request, so half the
   request would be exceeded regularly and the service would throttle (and be packed onto
   busier nodes). Want: a week or more of usage percentiles at fine resolution, the peak
   periods, the latency SLO, and the owner's view of why it's sized that way.
2. Each remaining pod must carry its share of the load: total peak usage divided by 3, plus
   headroom, so per-pod requests usually go up. Check the replica count still meets the
   availability rule (N+1, zones), and watch latency and throttling after the change.
3. PodDisruptionBudgets that allow no disruption; pods with local storage (emptyDir) or
   without a controller; the `cluster-autoscaler.kubernetes.io/safe-to-evict: "false"`
   annotation; system pods that can't move; node utilisation still above the scale-down
   threshold because of other pods; a minimum node count on the pool.
4. HPA's CPU target is a percentage of the request. A smaller request makes the same usage
   a higher percentage, so the HPA added replicas. Retune the target (or the metric) with
   the request.
5. Load balancers and forwarding rules, persistent disks and snapshots, log ingestion,
   cross-zone and internet egress, idle node capacity, per-operation charges.
6. Who owns it (labels, project), what it was for, when it was last attached, whether
   anything (a backup policy, a compliance retention rule) requires it. Take a snapshot, delete
   the disk, and keep the snapshot for an agreed period.

</details>

## Further reading

- *Cloud FinOps*, 2nd ed. (Storment, Fuller): ch 15 (usage optimisation: idle resources,
  rightsizing mistakes, storage and network, tracking savings), ch 23 (containers:
  bin-packing, QoS classes, cluster sizing responsibilities).
- *Platform Engineering for Architects* (Korbacher, Grabner, Lipsig): ch 8 (hidden cost
  drivers, autoscaling that saves money, scale to zero, logging volume).
- *Cloud Native Anti-Patterns* (Bachlmayr, Ziegelaar, Blockley, Zivic): ch 4 (non-obvious
  costs: egress, snapshots, verbose logging, idle leftovers).
- *Hands-On Serverless Applications with Go* (Mohamed Labouardy): ch 13 (sizing memory from
  evidence, paying to wait, log ingestion as a hidden cost).
- GKE cost-optimisation best practices:
  <https://cloud.google.com/architecture/best-practices-for-running-cost-effective-kubernetes-applications-on-gke>
- Cluster autoscaler on GKE (scale-down rules, profiles):
  <https://cloud.google.com/kubernetes-engine/docs/concepts/cluster-autoscaler>
- Recommender: <https://cloud.google.com/recommender/docs/recommenders>
- Cloud Logging pricing and exclusions: <https://cloud.google.com/stackdriver/pricing> and
  <https://cloud.google.com/logging/docs/routing/overview>
- Kubernetes, HPA algorithm details: <https://kubernetes.io/docs/tasks/run-application/horizontal-pod-autoscale/#algorithm-details>
