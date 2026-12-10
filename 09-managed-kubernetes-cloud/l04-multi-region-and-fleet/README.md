# l04 Multi-region clusters, fleets and cost

By the end you can design how a service runs across regional clusters in several regions,
deliver it to every cluster from one definition (Argo CD ApplicationSets, or fleet tools like
Config Sync) with a safe rollout order, plan failover that respects data residency and real
capacity, plan quota and addresses for the fleet, and explain where the money goes and which
levers (commitments, Spot, right-sizing, cost allocation) move it.

## Why it matters on a platform team

A large estate is not one cluster made bigger. It's many regional clusters, often one or more
per region per environment, that must look the same, change in a controlled order, and cover
for each other when a region fails. The platform team owns the machinery that makes "deploy
checkout" mean "deploy it to 14 clusters, staging first", and the plan that says where
traffic goes when `europe-west1` is down. It also owns most of the bill.

## Concepts

### Why many clusters, and how they're grouped

One regional cluster survives a zone failure (l01). It doesn't survive a region failure, a bad
cluster-wide change (a broken admission webhook, a CNI upgrade gone wrong), or the cluster
size limits. So large platforms run several, and the shape is usually:

- **Per region:** serve users close to them, keep data in its jurisdiction, and limit a
  region outage to that region's users.
- **Per environment:** sandbox, staging and prod are separate clusters, often separate
  projects or accounts, so a mistake in one can't touch another.
- **Sometimes per tier or tenant:** a separate cluster for PCI workloads, or for noisy batch.

The cost of many clusters is consistency: every cluster needs the same add-ons, policies,
namespaces, RBAC and versions. The clusters themselves come from one Terraform module
instantiated per region with that region's provider configuration (08
[l02](../../08-terraform/l02-module-design/) and [l08](../../08-terraform/l08-advanced-providers/));
what runs **inside** them is what fleet tooling is for.

### Fleets

A GKE **fleet** is a logical grouping of clusters (usually one fleet per environment, hosted
in a fleet host project) that fleet-level features operate on: **Config Sync** (GitOps
for cluster configuration), **Policy Controller**, multi-cluster Services and multi-cluster
Gateways (l03), and fleet-wide identity: the workload pool (l02) is per project, so a fleet's
clusters in one project share **namespace sameness**, where `checkout/checkout-api` is
the same identity in every cluster. Treat that as a design rule: the same namespace name means
the same team and the same trust, everywhere in the fleet.

Which fleet features need which edition or licence has changed over time (as of 2026-12,
check the fleet management docs below).

EKS has no fleet object. The equivalents are assembled: AWS Organizations and accounts for
grouping, EKS add-ons and Terraform modules for sameness, Argo CD or Flux for delivery, and
the Amazon EKS connector to see non-EKS clusters in the EKS console.

### Delivering to many clusters: Config Sync and ApplicationSets

**Config Sync** runs an agent in each fleet cluster that pulls from a Git repository (or an
OCI image) and applies it, with fleet-level settings choosing which clusters get which
configuration. It's well suited to platform baseline config: namespaces, RBAC, quotas,
network policies.

**Argo CD ApplicationSets** are the common choice for application delivery, from one Argo CD
(often in a management cluster) to all workload clusters. An ApplicationSet is a template plus
**generators** that produce parameters; one Application is rendered per parameter set. The
**cluster generator** produces one parameter set per cluster registered with Argo CD (each is a
Secret with labels), filtered by a label selector:

```yaml
apiVersion: argoproj.io/v1alpha1
kind: ApplicationSet
metadata: {name: payments-api, namespace: argocd}
spec:
  goTemplate: true
  goTemplateOptions: ["missingkey=error"]
  generators:
    - clusters:
        selector:
          matchLabels: {env: prod}
  template:
    metadata:
      name: 'payments-api-{{.name}}'
      labels: {app: payments-api, region: '{{.metadata.labels.region}}'}
    spec:
      project: payments
      source:
        repoURL: https://git.example.com/platform/deploy-config.git
        targetRevision: main
        path: 'apps/payments-api/overlays/prod/{{.metadata.labels.region}}'
      destination:
        server: '{{.server}}'
        namespace: payments
```

The parameters a cluster generator exposes include `.name`, `.server` and
`.metadata.labels.*`. Things that bite:

- **Name collisions.** A template name without a per-cluster part (`name: payments-api`)
  renders the same name for every cluster; the controller won't create duplicates.
- **Destination.** `https://kubernetes.default.svc` is the cluster Argo CD itself runs in.
  Hard-code it in a multi-cluster template and every Application deploys to the management
  cluster.
- **Template syntax.** With `goTemplate: true`, fields are `{{.metadata.labels.region}}` (or
  `{{index .metadata.labels "region"}}`); the older default syntax is `{{metadata.labels.region}}`
  without the dot. Mixing them is a render error. `missingkey=error` turns a missing label
  into an error instead of a silent `<no value>` in a path.
- **Selector blast radius.** An empty selector (`{}`) also matches the local `in-cluster`.
  Select on explicit labels, and label every cluster Secret (`env`, `region`, `residency`) in
  the same Terraform that registers it.

Other generators: **list** (fixed parameters), **git** (one Application per directory or
config file in a repo), **matrix** and **merge** (combine two generators, such as clusters x
apps).

### Rollout order across the fleet

Deploying to every cluster at once turns a bad release into a global outage. A safe order:
staging clusters, then **one canary** prod cluster (low traffic, or a region with good
fallback), then the rest of prod in waves, with health gates between them.

**Progressive syncs** (`strategy.type: RollingSync`) let one ApplicationSet do this. Steps
select generated Applications **by their labels** (`matchExpressions`, all of which must
match); each step syncs
only after the previous step's Applications are Healthy; `maxUpdate` limits how many in a step
sync at once. With RollingSync, the controller turns off automated sync on the generated
Applications, and an Application that no step selects is **left out** of the rollout and must
be synced by hand. The docs don't say which step wins when an Application matches two, so
keep steps **disjoint** (hence the `NotIn` below). As of 2026-12 the Argo CD docs call progressive syncs beta (since v3.3) and
it must be enabled on the ApplicationSet controller; check the version you run.

```yaml
  strategy:
    type: RollingSync
    rollingSync:
      steps:
        - matchExpressions: [{key: env, operator: In, values: [staging]}]
        - matchExpressions: [{key: region, operator: In, values: [europe-west4]}]
        - matchExpressions:
            - {key: env, operator: In, values: [prod]}
            - {key: region, operator: NotIn, values: [europe-west4]}
          maxUpdate: 2
```

Version upgrades of the clusters follow the same pattern (l01): release channels per
environment (staging on Regular a few weeks ahead of prod on Stable, for example), or
maintenance windows staggered by region, so a bad GKE version hits staging first.

### Multi-region traffic and failover

Getting users to the right cluster:

- **One global load balancer** in front of all regions (GKE multi-cluster Gateway, l03):
  users go to the closest healthy backends; when a region's backends fail health checks,
  traffic shifts automatically. Simple, fast, and it spreads failover load by proximity, not
  by your plan.
- **DNS-based** steering (Cloud DNS routing policies, Route 53 latency/failover/geolocation
  records) in front of one load balancer per region: more control (including geofencing),
  slower (DNS TTLs, clients that cache).

Either way, failover is a **capacity** and **data** question before it's a traffic question:

- **Capacity:** the surviving region must absorb the failed region's peak on top of its own.
  That means headroom (paid for, idle), or autoscaling that can actually get the nodes:
  quota, IP space and, in a regional outage, stock in the other region when everyone else
  fails over too. Write the arithmetic down per pair.
- **Data residency:** some users' data (and sessions, logs and caches containing it) may not
  be processed outside a jurisdiction. Failover targets must respect that, which often
  means EU fails over only within the EU, even if a US region has more room.
- **State:** the service fails over only as fast as its data. Stateless tiers move in
  seconds; databases need cross-region replicas and a promotion procedure (Cloud SQL
  cross-region replicas, Spanner multi-region, Aurora global databases) with known RPO and RTO.

**Failover drills.** A failover you haven't exercised is a hope. Drill per region on a
schedule: drain the region at the load balancer (or scale its backends to zero), watch the
other regions absorb it (latency, error rate, autoscaler activity, quota errors), then restore.
Start in staging, then prod at low traffic. Write down what broke; it's usually a quota, a
hard-coded regional endpoint, or a dependency that only ran in one region.

### Quota and IP planning at fleet scale

Quotas are per project and per region, and multi-cluster designs hit them in ways one cluster
never does:

- **Compute:** CPUs (per family), GPUs, in-use and static IP addresses, persistent disk. Size
  them for **failover peak plus surge upgrades** (l01), not today's usage. Increases can take
  days; request them before the launch, not during the incident.
- **Networking:** forwarding rules, backend services, health checks, NEGs and firewall rules
  are project quotas too, and every Gateway and every Service of type LoadBalancer uses some.
  A shared VPC host project carries the network quotas for every service project.
- **IP space:** each cluster's node, pod and service ranges come from one plan (l07). At fleet
  scale, allocate per region and environment from a supernet, leave room for clusters you'll
  add, and keep the plan as code.

On AWS the same: Service Quotas per account and region (vCPUs per instance family class,
Elastic IPs, load balancers, ENIs), and VPC CIDRs per region from one IPAM plan (Amazon VPC
IPAM).

Watch quota as a metric (usage over limit per region), with alerts well below 100%.

### Cost

Where a GKE bill goes: nodes (by far the largest, usually), cluster management fees, load
balancers and their data processing, network egress (cross-region and internet), persistent
disks and snapshots, logging and monitoring volume. The levers:

- **Right-sizing.** Requests drive scheduling and therefore node count. Requests far above
  real usage waste nodes; requests far below make nodes overcommitted and noisy. Use VPA
  recommendations (or GKE's cost-optimisation insights) to set them from observed usage.
  Autopilot bills by requests, so right-sizing is the bill directly.
- **Bin-packing.** The cluster autoscaler's `optimize-utilization` profile, ComputeClasses
  (l01) and fewer, larger pools improve how full nodes are.
- **Spot VMs.** Same machines at a large discount, but Google can reclaim them at any time
  with about **30 seconds**' notice. Use them for workloads that tolerate a node disappearing:
  stateless services with several replicas and PDBs, idempotent queue workers, CI, batch.
  Not for single-replica components, local-disk state, or anything a policy says must not be
  preemptible. In GKE, Spot node pools get the label `cloud.google.com/gke-spot=true`; taint
  them so only workloads that opt in land there.
- **Committed use discounts (CUDs).** Commit to a level of usage for one or three years at a
  discount. **Resource-based** CUDs commit to vCPUs and memory in a region; **flexible**
  (spend-based) CUDs commit to an hourly spend that applies across regions and machine
  families, and cover Autopilot. Commit to the **baseline you use all the time**, not the
  average or the peak: unused commitment is paid for anyway. Spot and autoscaling cover the
  rest.
- **GKE cost allocation.** Turn it on per cluster and the Cloud Billing export breaks node
  costs down by **namespace and Kubernetes label**, so each team sees its share. It allocates
  by requests, which is another reason requests should be honest.

```bash
gcloud container clusters update shop-prod-use1 --location=us-east1 --enable-cost-allocation
```

AWS mapping: **Savings Plans** (Compute Savings Plans cover EC2, Fargate and Lambda across
regions and families; EC2 Instance Savings Plans are narrower and cheaper) and Reserved
Instances for commitments; **Spot** instances with a two-minute interruption notice (Karpenter
and managed node groups handle interruptions, with capacity-type labels); **split cost
allocation data for EKS** in the Cost and Usage Report for per-pod costs; Kubecost or
OpenCost on either cloud.

## Try it

Render an ApplicationSet in your head, then check yourself against the real thing if you
have Argo CD (any cluster with Argo CD and two registered clusters will do):

```bash
# ApplicationSet dry-run: renders the Applications without creating them (Argo CD 2.8+)
argocd appset create --dry-run -o yaml applicationset.yaml
```

Without Argo CD, do it on paper with the challenge's `fleet.json`:

```bash
cd challenge
jq -r '.argocdClusters.clusters[] | select(.labels.env == "prod") | "\(.name) \(.server) \(.labels.region)"' fleet.json
jq -r '.checkoutTraffic | to_entries[] | select(.key | startswith("_") | not)
       | "\(.key) peak \(.value.peakRps) headroom \(.value.maxRps - .value.peakRps)"' fleet.json
```

For each prod cluster, list which others could absorb its peak, then strike out the ones the
residency rules forbid. If a cluster is left with no option, you've found a capacity gap
the DR review needs to hear about.

## Common mistakes

- **One ApplicationSet template, one Application name.** Collisions; most clusters get
  nothing.
- **`server: https://kubernetes.default.svc` in a multi-cluster template.** Everything lands
  on the management cluster.
- **Selectors on labels nobody set**, or an empty selector that includes `in-cluster` and
  the sandbox.
- **RollingSync steps that don't cover every Application.** The uncovered ones are silently
  out of the rollout.
- **Failover by proximity only**, ignoring residency: EU users served from the US during an
  outage, which is a compliance incident on top of the outage.
- **Failover capacity that exists only in the autoscaler's `max`.** Quota, IPs and regional
  stock decide whether the nodes really appear.
- **Committing to peak usage.** The commitment is paid every hour, used or not.
- **Spot for single-replica or stateful components.** Every preemption is an outage or a
  recovery.
- **Cost allocation without honest requests.** Teams are charged for what they request, so
  requests become a negotiation instead of a measurement.

## AWS ↔ GCP

| | GCP / GKE | AWS / EKS |
|---|---|---|
| Group clusters | fleet (fleet host project) | Organizations / accounts; no cluster-group object |
| Baseline config to every cluster | Config Sync, Policy Controller | Argo CD / Flux; EKS add-ons; Kyverno / Gatekeeper |
| App delivery to many clusters | Argo CD ApplicationSets (either cloud) | Argo CD ApplicationSets, Flux |
| One L7 entry for all regions | multi-cluster Gateway (global LB) | Global Accelerator, Route 53, CloudFront, VPC Lattice |
| DNS steering | Cloud DNS routing policies | Route 53 routing policies |
| Quotas | per project and region (Cloud Quotas) | Service Quotas per account and region |
| Address planning | one VPC plan, Shared VPC | Amazon VPC IPAM |
| Commitments | resource-based and flexible CUDs | Savings Plans, Reserved Instances |
| Preemptible capacity | Spot VMs (~30 s notice) | Spot Instances (2 min notice) |
| Cost per namespace | GKE cost allocation in the billing export | split cost allocation data for EKS (CUR) |

## Check yourself

1. Why do large platforms run several regional clusters per region and environment rather
   than one very large cluster?
2. An ApplicationSet with a cluster generator creates one Application and reports an error
   for the rest. Name the most likely template mistake.
3. Your rollout's steps are `env=staging`, `region=us-east1`, `env=prod`. Which Applications
   are in step 2, and is that a good canary?
4. The EU region's surviving cluster can only absorb 80% of the other EU cluster's peak. What
   are the options, and which one is the residency rule ruling out?
5. A node pool runs a single pgbouncer pod per cluster. Spot or not? What would have to
   change?
6. On-demand usage over 90 days: minimum 380 vCPUs, median 610, peak 1140. What do you commit
   to, and what covers the rest?

<details>
<summary>Answers</summary>

1. To limit blast radius (a bad cluster-wide change or a region outage affects one cluster),
   to serve users and keep data in-region, to separate environments, and to stay within
   cluster scaling limits. The price is sameness, which fleet tooling buys back.
2. The template's `metadata.name` doesn't include a per-cluster parameter (such as
   `{{.name}}`), so every Application has the same name.
3. Every Application labelled `region: us-east1`: the us-east1 prod cluster, and also the
   us-east1 **staging** cluster, which step 1 already selects. The steps overlap, and Argo CD
   doesn't define which step an Application matching two belongs to; and step 3 overlaps step
   2 as well. Make them disjoint. As a canary it's also poor if us-east1 is the busiest region:
   a bad release hits the most users first.
4. Add capacity (raise the autoscaler max and the quota behind it, or keep more warm
   headroom), shed load (degrade non-essential features during failover), or accept a partial
   outage. Failing EU traffic over to a US region is what residency rules out.
5. Not on Spot: one replica means every preemption is an outage. It would need several
   replicas behind a Service, a PDB, and clients that reconnect, and even then, check whether
   the pooled connections survive.
6. About 380 vCPUs, the level in use every hour. Autoscaled on-demand capacity and Spot (for
   tolerant workloads) cover everything above it.

</details>

## The challenge

[challenge/README.md](challenge/README.md): fix an ApplicationSet so checkout reaches exactly
the staging and prod clusters with a staging → canary → prod RollingSync, and write the
fleet plan (failover targets under residency and capacity, Spot-eligible pools, the
commitment level). Graded offline by rendering the ApplicationSet against the fleet.

## Further reading

- *Mastering Elastic Kubernetes Service on AWS*, 2nd ed. (Orr): ch 13 (Application Recovery
  Controller and zonal shift), ch 24 (scaling, Karpenter and Spot), ch 26 (cost management and
  split cost allocation).
- *AWS for Solutions Architects*, 2nd ed.: ch 3 (redundancy patterns, RTO and RPO), ch 4
  (Route 53 routing policies, Global Accelerator, Transit Gateway).
- GKE fleet management overview (version-sensitive, as of 2026-12):
  <https://cloud.google.com/kubernetes-engine/fleet-management/docs>
- Fleet namespace sameness and workload identity:
  <https://cloud.google.com/kubernetes-engine/fleet-management/docs/fleet-concepts>
- Config Sync overview: <https://cloud.google.com/kubernetes-engine/enterprise/config-sync/docs/overview>
- Multi-cluster Gateways:
  <https://cloud.google.com/kubernetes-engine/docs/how-to/deploying-multi-cluster-gateways>
- Argo CD ApplicationSet cluster generator:
  <https://argo-cd.readthedocs.io/en/stable/operator-manual/applicationset/Generators-Cluster/>
- Argo CD ApplicationSet Go templates:
  <https://argo-cd.readthedocs.io/en/stable/operator-manual/applicationset/GoTemplate/>
- Argo CD progressive syncs (beta, version-sensitive, as of 2026-12):
  <https://argo-cd.readthedocs.io/en/stable/operator-manual/applicationset/Progressive-Syncs/>
- Cloud quotas: <https://cloud.google.com/docs/quotas/overview>
- Spot VMs on GKE: <https://cloud.google.com/kubernetes-engine/docs/concepts/spot-vms>
- Committed use discounts: <https://cloud.google.com/docs/cuds>
- GKE cost allocation: <https://cloud.google.com/kubernetes-engine/docs/how-to/cost-allocations>
- GKE cost-optimisation best practices:
  <https://cloud.google.com/architecture/best-practices-for-running-cost-effective-kubernetes-applications-on-gke>
- EKS best practices (cost, reliability): <https://docs.aws.amazon.com/eks/latest/best-practices/introduction.html>
- Split cost allocation data for EKS:
  <https://docs.aws.amazon.com/cur/latest/userguide/split-cost-allocation-data.html>
- Compute Savings Plans: <https://docs.aws.amazon.com/savingsplans/latest/userguide/what-is-savings-plans.html>
- Amazon VPC IPAM: <https://docs.aws.amazon.com/vpc/latest/ipam/what-it-is-ipam.html>
