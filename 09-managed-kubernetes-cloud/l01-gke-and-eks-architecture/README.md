# l01 GKE and EKS architecture: who runs what, and how clusters change

By the end you can say exactly which parts of a GKE or EKS cluster the provider runs and which
you run, choose between GKE Standard, GKE Autopilot and the EKS compute options, write an
upgrade plan for a regional cluster (versions, order, per-pool strategy, maintenance window,
exclusions) that fits its quota, and make a workload survive the node drains that every
upgrade causes.

## Why it matters on a platform team

A multi-region GKE estate is dozens of clusters, each upgraded several times a year whether
you plan it or not: release channels move the versions, and GKE upgrades the nodes. The
platform team decides **when** (maintenance windows and exclusions), **how** (surge or
blue-green, per pool), and makes sure the services on top don't notice. Most "the upgrade
broke us" incidents are not version bugs. They are a PodDisruptionBudget that blocks every
drain, a deployment with one replica, a node pool nobody upgraded for a year, or surge nodes
that don't fit the quota.

## Concepts

### The control plane is the product

A managed Kubernetes service runs the **control plane** for you: the API server, etcd, the
scheduler, the controller managers, and the cloud integration. You never see those machines.
What you get is an endpoint and an SLA.

| | GKE | EKS |
|---|---|---|
| Control plane | Google-managed; zonal clusters have one replica in one zone, regional clusters have replicas in three zones | AWS-managed, always spread across three AZs in the region |
| Where you see it | `gcloud container clusters describe` (version, endpoint, settings) | `aws eks describe-cluster` |
| Price (as of 2026-12, check the pricing pages) | cluster management fee per cluster-hour; one zonal or Autopilot cluster per billing account is covered by a free-tier credit | per cluster-hour; a higher rate once a version is in extended support |
| Control-plane upgrades | automatic, on the release channel's schedule, inside your maintenance policy | you start them (`aws eks update-cluster-version`); AWS upgrades automatically only when a version leaves extended support |

What stays yours on both: the nodes' workloads, add-ons you install, every manifest, the
network design, IAM, and the upgrade of anything that has a version and runs in the cluster.

### Regional versus zonal (GKE)

- A **zonal** GKE cluster has a single control-plane replica. While it upgrades, the API is
  unavailable for a few minutes: running pods keep running, but deployments, autoscaling and
  anything that talks to the API stall. Fine for dev, wrong for production.
- A **regional** cluster replicates the control plane across three zones and spreads node
  pools across the region's zones. Control-plane upgrades happen one replica at a time, so the
  API stays up.

A trap with regional node pools: `--num-nodes` (and Terraform's `node_count`) is **per zone**.
`--num-nodes=3` in a three-zone region gives nine nodes, and nine times the bill.

EKS has no zonal option: the control plane is always multi-AZ, and node placement follows
the subnets you give each node group.

### How nodes are provided

**GKE Standard.** You create **node pools**: groups of identical VMs (machine type, image,
labels, taints, service account) managed by a managed instance group per zone. You pay for
the VMs. You choose the upgrade strategy per pool.

**GKE Autopilot.** Google runs the nodes too. You submit pods; GKE provisions capacity for
them, applies security defaults (no privileged pods unless allowlisted, no SSH, Workload
Identity always on), upgrades everything, and bills mostly by the pods' resource requests.
Autopilot clusters are always regional and always on a release channel. It's a good default
for most services; teams keep Standard where they need node-level control (special kernels,
DaemonSets that need host access, specific GPU setups, or tight bin-packing economics).

**EKS managed node groups.** An Auto Scaling group of EC2 instances that EKS creates and
updates for you: you choose instance types, AMI type, capacity type (on-demand or Spot),
labels and taints. Version updates replace instances.

**EKS self-managed nodes.** Your own Auto Scaling groups joined to the cluster. Full control,
full responsibility.

**EKS Fargate.** One small VM per pod, chosen by a **Fargate profile** (namespace and labels).
No nodes to manage, but no DaemonSets, no privileged pods, and load balancers must target pod
IPs. Most often used for a few isolated workloads, not a whole platform.

**EKS Auto Mode.** AWS manages compute, and also core add-ons (VPC CNI, CoreDNS,
kube-proxy, the EBS CSI driver, load balancing) as part of the service. Nodes come from
built-in Karpenter-style NodePools, run a locked-down AWS image, and are replaced regularly
(they have a maximum lifetime; as of 2026-12 the documented maximum is 21 days). It's the
closest EKS equivalent to Autopilot, though you still see and select nodes. Check the Auto
Mode docs for the current list of what it manages.

### Scaling nodes: cluster autoscaler, NAP and ComputeClasses, Karpenter

- **Cluster autoscaler** (both clouds): adds nodes to an **existing** pool or group when pods
  are Pending for lack of room, and removes underused nodes when their pods fit elsewhere. It
  can only create what a pool already defines. On GKE it's built in and configured per pool
  (min and max nodes) plus a cluster-wide profile (`balanced` or `optimize-utilization`).
- **GKE node auto-provisioning (NAP)** goes further: it **creates** node pools with machine
  shapes that fit pending pods, within limits you set.
- **GKE ComputeClasses** (`apiVersion: cloud.google.com/v1`, `kind: ComputeClass`) describe a
  prioritised list of node shapes ("Spot n2d first, then on-demand n2d, then e2"), whether
  GKE may create pools for them, and whether to move workloads back to the preferred shape
  when it becomes available. A workload selects a class with the node selector
  `cloud.google.com/compute-class: NAME`. They work on Standard and Autopilot, and are the
  current way to express "what nodes this workload runs on" on GKE.
- **Karpenter** (EKS, open source, built into Auto Mode) skips node groups entirely: from
  `NodePool` and `EC2NodeClass` objects it launches whichever instance type fits the pending
  pods, consolidates underused nodes, and replaces nodes that **drift** from their spec (for
  example when a new AMI is published). Disruption budgets limit how many nodes it replaces at
  once.

| Need | GKE | EKS |
|---|---|---|
| Scale a fixed node shape | cluster autoscaler on a node pool | cluster autoscaler on a managed node group |
| Pick node shapes per workload | ComputeClasses, NAP | Karpenter NodePools |
| Don't manage nodes at all | Autopilot | Auto Mode, or Fargate per workload |

### Node images

GKE nodes run **Container-Optimized OS** (`COS_CONTAINERD`, the default) or Ubuntu
(`UBUNTU_CONTAINERD`); the image version follows the node's GKE version, so a node upgrade is
also an OS upgrade. EKS nodes run Amazon Linux 2023 or Bottlerocket images (Amazon Linux 2
images ended with the older Kubernetes versions; check the AMI docs for the current list as of
2026-12). On both, **changing the image replaces the nodes**, the same way a version upgrade
does.

### Versions, release channels and support

Kubernetes ships a minor version roughly every four months. Both clouds support each minor
version for about **14 months** of standard support, then offer **extended support** for
roughly another year at extra cost (as of 2026-12: GKE's Extended channel up to 24 months
in total, EKS up to 26 months; check the version pages below).

**GKE release channels.** A cluster enrols in one:

| Channel | Gets versions | Use for |
|---|---|---|
| Rapid | first, soon after upstream | testing what's coming |
| Regular (default) | after Rapid has run them for a while | most production |
| Stable | last | risk-averse production |
| Extended | as Regular, but can stay on a minor version for the extended period | when you must stay on a minor for longer, paying for it |

Each channel offers a set of **valid versions** and an **auto-upgrade target**. GKE upgrades
the control plane, then the nodes, towards the target over time. "No channel" (static
versions) is deprecated (GKE says it will be removed in June 2027, as of 2026-12).

**Version rules** you plan around (GKE, as of 2026-12):

- The control plane moves **one minor version at a time**; patch versions can be skipped.
- Nodes may not be **newer** than the control plane, and may be at most **two minor versions
  older** (upstream Kubernetes allows kubelets three minors behind; GKE's supported skew is
  stricter). A pool more than two behind must be upgraded **before** the control plane moves
  again.
- Node pools **can** skip minor versions (1.32 straight to 1.34).

EKS is the same in outline: control plane one minor at a time (`aws eks update-cluster-version`),
then nodes, which follow the upstream skew policy. Before upgrading, check **EKS upgrade
insights** (`aws eks list-insights`), which flags deprecated API use and add-on
incompatibilities, and upgrade add-ons (VPC CNI, CoreDNS, kube-proxy) to versions that match.

### Node upgrade strategies

Every node upgrade replaces nodes, and every replaced node is **drained**: cordoned (no new
pods), then its pods are evicted through the eviction API, which respects
**PodDisruptionBudgets**. How GKE replaces them is per node pool:

**Surge (the default).** Two numbers:

- `maxSurge`: extra nodes GKE may create at once. Each new node is created, becomes ready,
  then an old node is drained and deleted.
- `maxUnavailable`: existing nodes that may be taken down at once without a replacement first.

Default `maxSurge=1, maxUnavailable=0`. In a multi-zone pool both apply **per zone**, and zones
are upgraded **one at a time**, so the most extra nodes you need at any moment is `maxSurge`,
not `maxSurge` times the zones, and settings above the zone's node count gain nothing.
Surge nodes need **quota** (CPUs, GPUs, IPs in the subnet); if they can't be created the
upgrade stalls. When there is no spare capacity at all (a GPU pool with no spare GPU quota),
use `maxSurge=0, maxUnavailable=1`: capacity drops by a node at a time, but the upgrade can run.

```bash
gcloud container node-pools update general --cluster=shop-prod-use1 --location=us-east1 \
  --max-surge-upgrade=2 --max-unavailable-upgrade=0
```

**Blue-green.** GKE creates a complete new (**green**) set of nodes, cordons the old
(**blue**) ones, drains them in batches, **soaks** (waits while you watch), and only then
deletes blue. Until blue is deleted you can **roll back**: GKE uncordons blue and removes
green, with no waiting for new VMs. The price is double the pool's resources for the duration
(quota is checked before it starts). Use it for pools where a bad node image or version must be
reversible in minutes.

```bash
gcloud container node-pools update payments --cluster=shop-prod-use1 --location=us-east1 \
  --enable-blue-green-upgrade \
  --standard-rollout-policy=batch-node-count=2,batch-soak-duration=60s \
  --node-pool-soak-duration=3600s
```

The node-pool soak defaults to an hour; the total soak is capped at seven days. GKE also has
an **autoscaled blue-green** variant in preview (green starts empty and grows as workloads
move), and **short-lived upgrades** that it applies automatically to Flex-start and
queued-provisioning nodes (as of 2026-12; see the strategies page).

**A drain waits for PDBs, but not forever.** GKE respects PDBs and termination grace periods
for up to an hour per node during an upgrade, then proceeds anyway. A PDB that can never be
satisfied (for example `minAvailable: 1` on a one-replica deployment) doesn't stop the
upgrade; it makes it slow, and then the pod is deleted regardless.

**EKS equivalents.** Managed node group updates create new nodes in each AZ, drain and
terminate old ones, governed by `updateConfig.maxUnavailable` (or a percentage), with an
update strategy that either launches new instances first (the default) or terminates first
(`MINIMAL`, for constrained capacity such as GPUs); see "Understand each phase of node
updates" (version-sensitive, as of 2026-12). PDBs are respected, but the update fails rather
than forcing past a PDB unless you pass `--force`. Blue-green on EKS is something you build:
create a new node group, cordon and drain the old one, delete it when satisfied. Karpenter
replaces drifted nodes continuously, limited by its disruption budgets.

### Maintenance windows and exclusions (GKE)

Automatic upgrades only start inside the cluster's **maintenance window**, a recurring time
range (RFC 5545 recurrence):

```bash
gcloud container clusters update shop-prod-use1 --location=us-east1 \
  --maintenance-window-start=2026-01-06T07:00:00Z \
  --maintenance-window-duration=4h \
  --maintenance-window-recurrence='FREQ=WEEKLY;BYDAY=TU,WE,TH'
```

GKE requires the window to allow **at least 48 hours of maintenance in any 92-day period**,
counting only blocks of **4 hours or more** (as of 2026-12). An upgrade that runs past the end
of the window isn't stopped; it can finish outside it.

**Maintenance exclusions** block automatic upgrades for a period, with a **scope**:

| Scope | Control plane minor | Control plane patch | Node minor | Node patch | Max length |
|---|---|---|---|---|---|
| `no_upgrades` | blocked | blocked | blocked | blocked | 90 days (under 30 recommended) |
| `no_minor_upgrades` | blocked | allowed | blocked | allowed | up to end of support |
| `no_minor_or_node_upgrades` | blocked | allowed | blocked | blocked | up to end of support |

(GKE docs, as of 2026-12.) For a holiday freeze where security patches must still land on the
control plane but nothing should touch nodes, `no_minor_or_node_upgrades` is the fit.
`no_upgrades` also blocks control-plane security patches.

```bash
gcloud container clusters update shop-prod-use1 --location=us-east1 \
  --add-maintenance-exclusion-name=holiday-freeze \
  --add-maintenance-exclusion-start=2026-12-18T00:00:00Z \
  --add-maintenance-exclusion-end=2027-01-04T23:59:59Z \
  --add-maintenance-exclusion-scope=no_minor_or_node_upgrades
```

Exclusions are the reason pools fall behind. Every exclusion needs an owner and an end date,
and the pools it held back must be upgraded **before** the control plane's next minor, or
they fall outside the supported skew.

EKS has no equivalent because it doesn't auto-upgrade within support: your pipeline decides
when. The risk is the opposite one: falling into extended support (and its price) because
nobody scheduled the upgrade.

### Workloads that survive drains

The platform can make upgrades routine only if every workload tolerates losing a pod at any
time. The checklist, in the order it usually bites:

1. **More than one replica**, spread across nodes (topology spread or anti-affinity).
2. **A PDB that allows a disruption**: `maxUnavailable: 1` (or a `minAvailable` lower than
   the replica count). `minAvailable` equal to replicas blocks every voluntary eviction.
3. **A readiness probe**, so a replacement pod gets traffic only when it can serve.
4. **Graceful shutdown.** When a pod is deleted, the kubelet sends SIGTERM while, in parallel,
   the endpoint is removed from Services and kube-proxy and load balancers catch up. If the
   process exits immediately (nginx treats SIGTERM as "stop now"), requests routed to it in
   that gap fail. A short `preStop` sleep (a few seconds) keeps it serving until the endpoint
   is gone; the app should then finish in-flight requests before exiting, within
   `terminationGracePeriodSeconds`.

## Try it

On the practice cluster, see what a drain does to a single-replica deployment with a strict
PDB:

```bash
kubectl create namespace l01-try
kubectl -n l01-try create deployment web --image=nginx:1.27-alpine
kubectl -n l01-try create poddisruptionbudget web --selector=app=web --min-available=1
node=$(kubectl -n l01-try get pod -l app=web -o jsonpath='{.items[0].spec.nodeName}')
kubectl drain "$node" --pod-selector=app=web --ignore-daemonsets --timeout=20s
# expect: "Cannot evict pod as it would violate the pod's disruption budget", then a timeout
kubectl uncordon "$node"
kubectl -n l01-try scale deployment web --replicas=2
kubectl drain "$node" --pod-selector=app=web --ignore-daemonsets --timeout=60s
kubectl uncordon "$node"
kubectl delete namespace l01-try
```

Before the second drain, say what you expect: does it finish, and are both pods ever down at
once? (`--pod-selector` limits the eviction to this lesson's pods; the node is still cordoned
while it runs, so always uncordon.)

If you have `gcloud`, read the real version data (no cluster needed, only an authenticated
project):

```bash
gcloud container get-server-config --location=us-central1 \
  --flatten=channels --filter=channels.channel=REGULAR \
  --format='yaml(channels.channel,channels.defaultVersion,channels.validVersions)'
```

and on AWS: `aws eks describe-cluster-versions --query 'clusterVersions[].[clusterVersion,versionStatus,endOfStandardSupportDate]' --output table`.

## Common mistakes

- **`minAvailable` equal to replicas** (or one replica with `minAvailable: 1`). Drains wait,
  GKE gives up after an hour per node and deletes the pod anyway; EKS managed node group
  updates fail. `kubectl drain` prints `Cannot evict pod as it would violate the pod's
  disruption budget`.
- **No preStop delay** on a server that exits on SIGTERM: a handful of 502s or connection
  resets on every node upgrade.
- **Surge with no quota:** the upgrade stalls with quota errors on instance creation. Use
  `maxSurge=0` where nothing is spare, or blue-green only where double capacity fits.
- **Exclusions that never end**, and pools that fall more than two minors behind the control
  plane. Then the next control-plane upgrade is blocked or leaves an unsupported skew.
- **`no_upgrades` for a long freeze:** it blocks security patches too, and is capped.
- **`num-nodes` per zone** in a regional pool: three times the nodes you meant.
- **Zonal clusters in production:** API downtime on every control-plane upgrade.
- **On EKS, upgrading the control plane and forgetting add-ons:** an old VPC CNI or CoreDNS
  on a new control plane, or deprecated APIs that upgrade insights would have flagged.

## AWS ↔ GCP

| | GKE | EKS |
|---|---|---|
| Control-plane HA | regional cluster (three zones) | always three AZs |
| Nodes you configure | node pool (MIG per zone) | managed node group (Auto Scaling group) |
| Provider runs the nodes | Autopilot | Auto Mode; Fargate per pod |
| Flexible node shapes | ComputeClasses, node auto-provisioning | Karpenter NodePools |
| Version stream | release channels (Rapid/Regular/Stable/Extended) | standard then extended support per version; you choose when |
| Who upgrades the control plane | GKE, inside your maintenance policy | you (`update-cluster-version`) |
| Node upgrade | surge or blue-green per pool, automatic | managed node group update (`maxUnavailable`); Karpenter drift; Auto Mode automatic |
| Pause upgrades | maintenance exclusions | nothing to pause; you schedule them |
| Pre-upgrade checks | deprecation insights in the console / Recommender | EKS upgrade insights |

## Check yourself

1. A regional cluster's control plane is upgraded from 1.34 to 1.35. Which node pools must be
   upgraded first, and why?
2. A pool has four nodes in each of three zones and `maxSurge=2, maxUnavailable=0`. How many
   extra nodes does the upgrade need at peak, and how many nodes are being replaced at once?
3. When is blue-green worth double the capacity, and what does rollback actually do?
4. The freeze needs "no node changes, but control-plane security patches". Which exclusion
   scope, and why not `no_upgrades`?
5. A deployment has three replicas and a PDB with `maxUnavailable: 1`, and still drops
   requests during a drain. What's missing?
6. What's the EKS equivalent of a GKE release channel, and what's the risk it creates?

<details>
<summary>Answers</summary>

1. Any pool on 1.32 or older: after the control plane reaches 1.35, a 1.33 pool is two minors
   behind (allowed) but a 1.32 pool is three behind (outside GKE's supported skew). Upgrade
   those pools to at least 1.33 first; in general, keep every pool within two minors of where
   the control plane is **going**, not where it is.
2. Two extra nodes at peak (`maxSurge` applies per zone, and zones are upgraded one at a
   time), and up to two nodes in that zone are being replaced at once.
3. When a bad node change must be reversible in minutes without waiting for VMs, and the pool
   fits twice in quota. Rollback uncordons the blue (old) nodes and deletes the green ones; it's
   possible until blue is deleted after the soak.
4. `no_minor_or_node_upgrades`: it blocks minor upgrades and all node upgrades and allows
   control-plane patches. `no_upgrades` blocks the patches too (and is capped at 90 days).
5. Graceful termination: the pod exits on SIGTERM before Services and kube-proxy stop sending it
   traffic. A preStop sleep and a readiness probe close the gap (and spread replicas across
   nodes, so one drain doesn't take them all at once).
6. There isn't one: EKS doesn't auto-upgrade within support. You get control, and the risk of
   drifting into extended support (and its cost) or being force-upgraded at its end.

</details>

## The challenge

[challenge/README.md](challenge/README.md): plan a real-shaped 1.35 upgrade (versions, order,
per-pool strategy against quota, maintenance window, freeze exclusion), graded by simulation;
then make a storefront survive a surge-style drain on k3d with zero failed requests.

## Further reading

- *Mastering Elastic Kubernetes Service on AWS*, 2nd ed. (Orr): ch 2 (EKS architecture, support
  lifecycle and pricing), ch 8 (worker nodes and AMIs), ch 9 (Auto Mode), ch 12 (upgrading EKS
  clusters), ch 19 (Fargate).
- *AWS for Solutions Architects*, 2nd ed.: ch 13 (containers in AWS: ECS, EKS and Fargate).
- GKE cluster architecture: <https://cloud.google.com/kubernetes-engine/docs/concepts/cluster-architecture>
- Regional clusters: <https://cloud.google.com/kubernetes-engine/docs/concepts/regional-clusters>
- Autopilot overview: <https://cloud.google.com/kubernetes-engine/docs/concepts/autopilot-overview>
- ComputeClasses (version-sensitive, as of 2026-12):
  <https://cloud.google.com/kubernetes-engine/docs/concepts/about-custom-compute-classes>
- Release channels: <https://cloud.google.com/kubernetes-engine/docs/concepts/release-channels>
- GKE versioning and supported skew: <https://cloud.google.com/kubernetes-engine/versioning>
- Node upgrade strategies (surge, blue-green, autoscaled blue-green):
  <https://cloud.google.com/kubernetes-engine/docs/concepts/node-pool-upgrade-strategies>
- Configure node upgrade strategies:
  <https://cloud.google.com/kubernetes-engine/docs/how-to/node-pool-upgrade-strategies>
- Maintenance windows and exclusions (limits are version-sensitive, as of 2026-12):
  <https://cloud.google.com/kubernetes-engine/docs/how-to/maintenance-windows-and-exclusions>
- EKS Kubernetes version lifecycle:
  <https://docs.aws.amazon.com/eks/latest/userguide/kubernetes-versions.html>
- Updating an EKS cluster: <https://docs.aws.amazon.com/eks/latest/userguide/update-cluster.html>
- EKS managed node group update phases:
  <https://docs.aws.amazon.com/eks/latest/userguide/managed-node-update-behavior.html>
- EKS Auto Mode (version-sensitive, as of 2026-12):
  <https://docs.aws.amazon.com/eks/latest/userguide/automode.html>
- EKS Fargate: <https://docs.aws.amazon.com/eks/latest/userguide/fargate.html>
- Karpenter concepts: <https://karpenter.sh/docs/concepts/>
- Kubernetes version skew policy: <https://kubernetes.io/releases/version-skew-policy/>
- Disruptions and PodDisruptionBudgets:
  <https://kubernetes.io/docs/concepts/workloads/pods/disruptions/>
- Pod termination: <https://kubernetes.io/docs/concepts/workloads/pods/pod-lifecycle/#pod-termination>
