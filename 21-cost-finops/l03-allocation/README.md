# l03 Allocation: projects, labels, and who pays for a shared cluster

By the end you can design an allocation scheme from the GCP resource hierarchy and labels,
keep labels clean enough to trust, split a shared Kubernetes cluster's cost across teams
from pod requests, and decide where idle capacity and platform overhead land so that every
dollar of the cluster has an owner.

## Why it matters on a platform team

The cloud bill knows which VM ran, not which team's pods were on it. On a shared GKE
platform, most of the money goes to node pools that a dozen teams use at once, so without
allocation the platform team "owns" most of the bill and nobody else owns anything. Getting
allocation right is the precondition for every other part of FinOps: you can't set a budget,
spot an anomaly or ask a team to rightsize until the cost is theirs. And because the platform
team writes the defaults (templates, admission policies, the cost model), it is the team that
can make allocation automatic instead of a monthly argument.

## Concepts

### Two mechanisms: hierarchy and metadata

**Hierarchy** puts each resource in exactly one place. In GCP that's organisation → folders
(which can nest) → projects → resources. Every billing row carries its `project` and, in
`project.ancestors`, the folders above it. Hierarchy is:

- **complete**: every resource is in some project, so nothing escapes it;
- **mutually exclusive**: a resource can't be in two projects;
- **coarse**: one project often holds several services or teams.

**Metadata** is key/value pairs on resources: **labels** in GCP. Labels are:

- **fine-grained and overlapping**: label a VM `team=search, service=indexer, env=prod`;
- **incomplete by nature**: someone has to set them, some resource types can't carry them or
  don't pass them to billing, and they **aren't retroactive**: a label added on the 15th
  doesn't relabel the first half of the month's rows.

Use both. A common shape: **a project per product per environment** (`search-prod`,
`search-dev`), grouped in folders by business unit or environment, gives a complete,
unambiguous first cut and also separates production (often cost of goods sold to finance)
from development (R&D). Labels then split inside a project. Avoid a few giant shared projects
that many teams use: allocation then depends entirely on labels, and labels are never 100%.

A third mechanism comes after the bill: **enrichment**. Instead of copying cost centre,
business unit and owner onto every resource, put one key on it (`app=checkout-api`) and join
the billing data to a CMDB or service catalogue that maps the app to everything else. A
reorganisation then means editing one table, not relabelling thousands of resources.

### GCP labels vs tags

GCP has two key/value systems, and people confuse them:

- **Labels** are for organising and allocation. They appear in the billing export
  (`labels` for resource labels, `project.labels` for project labels). Keys and values allow
  only lowercase letters, digits, underscores and dashes, keys must start with a letter, both
  are at most 63 characters, and a resource can have up to 64 labels.
- **Tags** (Resource Manager tags) are for **policy**: IAM conditions and organisation
  policies can be written against them, and they inherit down the hierarchy. They're defined
  centrally with their allowed values, which makes them harder to misspell. They also appear
  in the billing export, but their purpose is governance.

The lowercase rule matters more than it looks: a scheme designed on a cloud that allows
`CostCenter=R&D` breaks on GCP, and the same string isn't a valid Kubernetes label value
either. Design for the strictest system you'll use.

### A label standard people can follow

- **Few required keys.** Three to five: something like `team`, `cost-center`, `env`,
  `service`. Each extra required key lowers compliance. Document optional keys separately.
- **Defined values.** A regex or an enum per key: `cost-center` matches `cc-[0-9]{4}`,
  `env` is one of `prod`, `staging`, `dev`. Owners are **teams or roles**, never people's
  names; people leave.
- **Applied by automation**, not typed by hand: Terraform `default_labels` on the provider,
  Helm chart values, service templates, and admission policies that reject or fill in
  missing labels (l06). Hand-typed labels drift: `prod`, `production`, `Prod` become three
  separate groups in every report, and billing comparisons are case-sensitive.
- **A default owner for what's left.** Every project has a default team (its project label),
  applied in post-bill logic, so an unlabelled resource still lands somewhere sensible, and
  the rule can change without relabelling anything.
- **Measure coverage by spend, not resource count.** 95% of resources labelled means little
  if the unlabelled 5% are the GPU nodes. Report "% of net cost with an owner" monthly,
  and publish the gap by team.

### Why containers break the bill

A GKE node is a VM, and the billing export prices the VM: its vCPUs, memory, disk. The node
runs pods from many teams, in a mix that changes every minute. Nothing in the VM's billing
row says whose pods were on it. To allocate, you need a second dataset, what ran where and
how big it was, joined to node prices. Tools that do this: **GKE cost allocation** (built in,
lands in the detailed billing export), **OpenCost** or **Kubecost** (in-cluster, from
Prometheus metrics and a price list), or your own job reading the Kubernetes API.

### Requests, usage, and the effective size of a pod

What should a pod pay for?

- **Requests** are what the scheduler reserves. A pod that requests 2 vCPU holds 2 vCPU of
  node capacity whether it uses it or not: nobody else can be scheduled into it. This is the
  usual basis for allocation, and it's what GKE Autopilot bills you for directly.
- **Usage** is what it consumed. A pod with low requests and no limits can burst far above
  its request and use capacity it didn't pay for.
- A fair compromise is **max(request, usage)** per resource per time slice: you pay for what
  you reserved, or more if you took more. Check how your tool does it; GKE cost allocation is
  request-based (see its docs for how it treats usage above requests).

Pods without requests (**BestEffort**) are a hole: they're allocated nothing, so their team's
cost reads $0 while they use real capacity. Requiring requests is an allocation rule as much
as a reliability rule.

The scheduler's notion of a pod's size, which is also what allocation should use, is per
resource: the **larger** of (a) the sum of all regular containers' requests and (b) the
largest single init container's request, because init containers run one at a time, before
the regular containers start. (Pod overhead from a RuntimeClass adds to that; native sidecars,
init containers with `restartPolicy: Always`, are counted with the regular containers.
Neither appears in this lesson.)

```
pod: init container 150m/200Mi, containers 80m/96Mi + 20m/32Mi
cpu:    max(150m, 80m + 20m)    = 150m
memory: max(200Mi, 96Mi + 32Mi) = 200Mi
```

### Splitting a node's cost into CPU and memory

A node's price covers CPU and memory together. To charge a pod for "250m and 512Mi" you need
a price per vCPU-hour and per GiB-hour. On GCP that is easy for most machine series, because
Compute Engine prices vCPU and memory as separate SKUs (that's why the billing export has
"N2 Instance Core" and "N2 Instance Ram" rows). A pod's cost for a period is then:

```
(cpu cores × $/vCPU-hour + memory GiB × $/GiB-hour) × hours
```

Use the **net** rates (after committed use and sustained use credits) if teams are to see
net cost (l02), or the cluster's costs won't add up to what the bill says.

### Idle capacity and shared overhead

Add up every pod's cost and you won't reach the node pool's cost. The difference is:

- **Idle (unallocated) capacity**: node CPU and memory no pod requested. Bin-packing, node
  sizes and autoscaler settings decide how big it is (l05).
- **System overhead**: kubelet and OS reservations, DaemonSets (log agents, CNI, monitoring),
  `kube-system`.
- **Shared platform services**: ingress controllers, the service mesh, the monitoring stack,
  running as ordinary pods but serving every team.

All of it must land somewhere, or the cluster never reconciles with the bill. The options,
and what each one teaches people:

| Where it goes | Effect |
|---|---|
| **The platform team** (owner of the cluster) | Platform controls node sizes, pools and the autoscaler, so it's accountable for packing. Most common for idle. |
| **Spread across tenants**, proportional to their direct cost | Every team's number reconciles to the bill. Careful teams subsidise wasteful ones, and teams can't reduce the share themselves. |
| **Nobody** (left unallocated) | Easy, and wrong: the cluster looks cheaper than it is, and nobody improves packing. |

A common policy is the one in the challenge: **shared platform services spread across
product teams in proportion to their direct cost, idle charged to the platform team**.
Agree it with both sides before you publish a single number.

### GKE cost allocation

Enabled per cluster (see [09 l04](../../09-managed-kubernetes-cloud/l04-multi-region-and-fleet/)
for the command), it splits node cost in the **detailed** billing export by **namespace** and
by **Kubernetes labels**, which appear as labels with a `k8s-` prefix (for example
`k8s-namespace` and `k8s-label/team`; check the docs for the exact keys your version
writes). Capacity no workload requested shows up under special values for unallocated and
system overhead (`kube:unallocated` and `kube:system-overhead` at the time of writing). Two
consequences:

- The labels it uses are **pod labels**, so the labels must be on the pod template, not only
  on the Deployment object. A Deployment labelled `team=search` whose pods aren't is
  invisible to allocation.
- It is request-based, so **pods without requests show up as unallocated cost**, not as the
  team's.

On **Autopilot**, each pod's requests are billed directly (with minimums and CPU:memory ratio
rules; certain compute classes are billed per node instead), so there's no node-level idle
cost for you to allocate, but over-requesting is waste on your bill rather than on a node.

### Namespaces and labels

- **Namespace per team** is the easy coarse cut, and the right default. It breaks down when
  teams share a namespace (a monolith split into services owned by different teams) or one
  team owns many namespaces.
- **Pod labels** (`team`, `cost-center`, `app`) cross namespace lines and carry the business
  mapping. Unlabelled pods land in an "unallocated" bucket, so enforce them at admission
  (l06).

## Try it

From `challenge/`, after `./setup.sh`, look at what allocation would have to work with:

```bash
kubectl --context k3d-practice get pods -A -l app.kubernetes.io/name \
  -o custom-columns='NS:.metadata.namespace,POD:.metadata.name,TEAM:.metadata.labels.team,CC:.metadata.labels.cost-center'
kubectl --context k3d-practice get pods -A -l app.kubernetes.io/name \
  -o custom-columns='POD:.metadata.name,CPU:.spec.containers[*].resources.requests.cpu,MEM:.spec.containers[*].resources.requests.memory,INIT_CPU:.spec.initContainers[*].resources.requests.cpu'
kubectl --context k3d-practice get pods -A -l app.kubernetes.io/name \
  -o custom-columns='POD:.metadata.name,QOS:.status.qosClass'
```

`<none>` in a requests column is a pod allocation can't see. Price one pod by hand with the
formula above and `data/pricing.json`, then compare it with the node pool's monthly cost.

## Common mistakes

- **Labels on the Deployment but not on the pod template.** Cost tools read pods.
- **Case and spelling drift** (`Checkout`, `checkout`, `check-out`): three teams in every
  report. GCP labels must be lowercase anyway.
- **People's names as owners.** The resource outlives the person's time on the team.
- **Pods without requests**, so a team's cost reads zero and the cluster's unallocated cost
  grows.
- **Requests far above usage**: the team pays for capacity it doesn't use, and the cluster
  needs more nodes. Far below: the team uses capacity it isn't charged for and risks
  eviction and CPU starvation.
- **Forgetting init containers** when sizing a pod, or summing them with the regular
  containers.
- **Leaving idle and overhead unallocated.** Team costs never add up to the bill, and nobody
  owns packing efficiency.
- **Changing the allocation rules without restating history.** A team's cost "jumps" because
  of a policy change, not a usage change.

## AWS ↔ GCP

| Concern | GCP | AWS |
|---|---|---|
| Hierarchy | organisation, folders, projects | organisation, OUs, accounts |
| Key/value metadata | labels (lowercase, 63 chars, 64 per resource); tags for policy | tags (case-sensitive, about 50 per resource); cost allocation tags must be **activated** in Billing before they appear in CUR, and only from then on |
| Default owner for untagged spend | project labels, post-bill rules | account-level mapping, **cost categories** with rules |
| Pod-level cost | GKE cost allocation in the detailed export (namespace, `k8s-label/...`) | **split cost allocation data for EKS** in CUR (per-pod rows, `split_cost` and `unused_cost`) |
| Pay-per-request Kubernetes | GKE Autopilot | EKS on Fargate (per pod, fixed size steps) |
| In-cluster allocation tools | OpenCost, Kubecost (either cloud) | OpenCost, Kubecost |

## Check yourself

1. Why start allocation with projects and folders rather than labels, and what do labels add
   that projects can't?
2. A pod has an init container requesting 200m/256Mi and two containers requesting
   100m/128Mi and 50m/64Mi. What does it count as for scheduling and for allocation?
3. A team's pods request 2 vCPU and use 0.3 vCPU on average. Another team's pods request
   nothing and use 0.5 vCPU. Under request-based allocation, who pays for what, and what
   would you change?
4. Give one argument for charging idle node capacity to the platform team and one for
   spreading it across tenants.
5. Your label coverage report says 97% of resources are labelled. Why might finance still
   say a quarter of the bill has no owner?
6. A team labels its Deployments `team=search` but GKE cost allocation shows nothing for
   `search`. What's the likely cause?

<details>
<summary>Answers</summary>

1. Every resource is in exactly one project, so hierarchy is complete and unambiguous, and
   owners recognise project names. Labels add detail inside a project (service, component,
   environment within a shared project) and can cross project boundaries, but they're never
   complete and not retroactive.
2. cpu max(200m, 150m) = 200m; memory max(256Mi, 192Mi) = 256Mi.
3. The first team pays for 2 vCPU (it reserved them); the second pays nothing while using
   0.5 vCPU of someone's capacity, which ends up in idle or overhead. Rightsize the first
   team's requests toward usage, and require requests (admission policy) so the second
   team's use becomes visible and theirs.
4. Platform: it controls node sizes, pools and autoscaling, so it can fix packing, and teams
   can't. Spread: every team's cost then reconciles to the bill, and teams see the full cost
   of running on the platform.
5. Coverage by count, not by spend: the unlabelled 3% may be the most expensive resources
   (node pools, GPU VMs, big disks), or the shared cluster's cost may be "labelled" with the
   platform team while it really serves everyone.
6. The label is on the Deployment object, not on `spec.template.metadata.labels`, so the
   pods don't carry it.

</details>

## Further reading

- *Cloud FinOps*, 2nd ed. (Storment, Fuller): ch 11 (allocation, shared costs, amortization),
  ch 12 (accounts, projects, tags and labels, hygiene, coverage by spend), ch 23 (containers:
  proportions, requests vs usage, idle capacity, QoS classes).
- *Cloud Native Anti-Patterns* (Bachlmayr, Ziegelaar, Blockley, Zivic): ch 4 (tagging
  taxonomy, enforcement in the pipeline, owners as roles).
- *Platform Engineering for Architects* (Korbacher, Grabner, Lipsig): ch 8 (designing tags
  for the strictest platform, tag catalogues, automating labels).
- *Mastering Elastic Kubernetes Service on AWS*, 2nd ed. (Orr): ch 26 (allocated, shared and
  idle cost; split cost allocation data; Kubecost).
- GCP labels: <https://cloud.google.com/resource-manager/docs/labels-overview>
- GCP tags vs labels: <https://cloud.google.com/resource-manager/docs/tags/tags-overview>
- GKE cost allocation: <https://cloud.google.com/kubernetes-engine/docs/how-to/cost-allocations>
- Kubernetes, resource management for pods and containers (init containers and effective
  requests): <https://kubernetes.io/docs/concepts/workloads/pods/init-containers/#resource-sharing-within-containers>
- OpenCost specification: <https://opencost.io/docs/specification>
