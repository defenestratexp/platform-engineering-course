# l05 EKS in depth: what GKE hides and EKS hands you

By the end you can work out how many pods an EKS node really holds and whether a scale-out
fits in its subnets, trace an engineer's `kubectl` call through access entries and RBAC,
read a Karpenter NodePool and say why it won't consolidate or which capacity it will buy,
order an EKS upgrade across control plane, add-ons and node groups, and say what the AWS Load
Balancer Controller's target type, Fargate and the EKS observability add-ons change for the
workloads on top.

## Why it matters on a platform team

l01 to l04 led with GKE, where Google runs the pod network, the node autoscaler, the
add-ons and the upgrades. On EKS each of those is a component in **your** cluster with its own
version, configuration and failure modes, and the platform team owns all of them. The
incidents look different too: pods stuck in `ContainerCreating` because a subnet ran dry,
an SRE locked out because the access entry names the wrong role, a bill that tripled because
a NodePool edit dropped Spot. This lesson is the EKS-specific knowledge that the GKE-first
lessons only mapped.

It builds on [06 l07](../../06-kubernetes-networking/l07-cloud-networking/) (VPC CNI basics,
the max-pods formula, prefix delegation and custom networking in outline), [l01](../l01-gke-and-eks-architecture/)
(EKS compute options, version lifecycle), [l02](../l02-workload-identity/) (IRSA and Pod
Identity) and [l03](../l03-gke-networking-and-lbs/) (the AWS Load Balancer Controller mapped
to GKE). It doesn't repeat them.

## Concepts

### The VPC CNI, one level down

06 l07 gave the shape: every pod gets a real VPC address from one of the node's ENIs, and the
instance type caps how many. On call you need the mechanism, because the numbers that matter
come from it.

**ipamd and the warm pool.** The `aws-node` DaemonSet runs `ipamd`, a daemon that attaches
ENIs to the node and claims addresses on them **before** pods ask, so a new pod gets an IP in
milliseconds instead of waiting for an EC2 API call. Those spare addresses are taken out of the
subnet whether a pod uses them or not. The settings on `aws-node` decide how much it holds:

| Setting | Effect |
|---|---|
| `WARM_ENI_TARGET` (default `1`) | keep this many whole ENIs' worth of free addresses on the node |
| `WARM_IP_TARGET` | keep this many free addresses instead (overrides the ENI target) |
| `MINIMUM_IP_TARGET` | never hold fewer than this many addresses in total |
| `WARM_PREFIX_TARGET` | in prefix mode, keep this many free `/28` prefixes |

With the default, an `m5.large` (3 ENIs, 10 addresses each) running 14 pods holds **three**
ENIs: two to cover 14 pods at 9 pod addresses per ENI, and a third kept spare. That's 30 subnet
addresses for 14 pods. Multiply by a scale-out and a `/24` per AZ disappears. Setting
`WARM_IP_TARGET` and `MINIMUM_IP_TARGET` trades that waste for more EC2 API calls (and a
small risk of throttling during big bursts): the same node then holds about `14 + WARM_IP_TARGET`
addresses plus one per ENI. AWS recommends the warm-IP settings for large clusters in small
subnets; check the "IP address management" best-practices page before choosing values.

**Max pods is a kubelet setting, not a CNI one.** The scheduler places pods by the node's
`allocatable` pod count, which comes from kubelet's `maxPods`. Nothing tells the scheduler how
many addresses the CNI can supply. If `maxPods` is higher than the CNI can serve, the
scheduler keeps placing pods and the extra ones sit in `ContainerCreating` with `failed to
assign an IP address to container`. So whatever sets `maxPods` must agree with the CNI mode:

- Managed node groups compute it for you from the instance type (and from prefix delegation
  when the AMI's bootstrap can see it is on; check after changing the CNI).
- A launch template with an AL2023 `NodeConfig` (`spec.kubelet.config.maxPods`) or a
  Bottlerocket `settings.kubernetes.max-pods` **overrides** it. Copying "110" from a blog post
  into one is a classic outage.
- Karpenter computes it per instance type from ENI limits unless the EC2NodeClass sets
  `kubelet.maxPods` (in the v1 API the kubelet block lives on the EC2NodeClass).
- AWS ships a `max-pods-calculator.sh` script in the EKS AMI repository that takes the
  instance type, CNI version and flags for prefix delegation and custom networking.

**Prefix delegation, precisely.** With `ENABLE_PREFIX_DELEGATION=true` (Nitro instances only;
on older Xen types like `m4` it has no effect) ipamd assigns a `/28` **prefix** (16 addresses)
to each ENI slot instead of one address. Three consequences people miss:

1. It only applies to **new** nodes and only if their `maxPods` is raised to match.
2. Each prefix must be a free, **aligned** `/28` in the subnet. A subnet with 200 free
   addresses scattered among node IPs and load balancer ENIs may have only a handful of free
   `/28` blocks; then prefix assignment fails while `AvailableIpAddressCount` looks healthy.
   A **subnet CIDR reservation** (`aws ec2 create-subnet-cidr-reservation --reservation-type
   prefix`) keeps a range free for prefixes, and a fresh, dedicated pod subnet avoids the
   problem.
3. It doesn't remove the pod ceiling, it moves it: AWS recommends at most 110 pods on
   instance types with fewer than 30 vCPUs and 250 above, for kubelet and container-runtime
   reasons, not addressing ones.

**Custom networking.** With `AWS_VPC_K8S_CNI_CUSTOM_NETWORK_CFG=true`, pods get addresses
from the subnet and security groups named in an `ENIConfig` (usually one per AZ, named after
the zone, selected with `ENI_CONFIG_LABEL_DEF=topology.kubernetes.io/zone`). The usual reason
is to put pods in a large secondary range (`100.64.0.0/16` from the CGNAT space) while nodes
stay in the routable subnets. The cost: the **primary ENI no longer hosts pods**, so max pods
drops by one ENI's worth (`(ENIs − 1) × (addresses − 1) + 2`) unless you also turn on prefix
delegation. Existing nodes keep their old layout until replaced.

**Security groups for pods.** With `ENABLE_POD_ENI=true`, the VPC resource controller attaches
a **trunk ENI** to each supported node and gives each pod selected by a `SecurityGroupPolicy`
its own **branch ENI** carrying the pod's security groups. Then a database security group can
allow "payments-api pods" instead of "every node". What it costs:

- Branch ENIs per node are limited by instance type (an `m5.large` supports 9, as of 2026-12;
  the table is in the controller's limits file). The controller advertises them as the
  extended resource `vpc.amazonaws.com/pod-eni`, and the matched pods request it, so when they
  run out the pods are **Pending** (the scheduler can see this limit, unlike IP exhaustion).
- The trunk ENI takes one of the node's ENI slots.
- Not every instance type supports trunking, and Fargate handles it differently; check the
  "security groups for pods" page for the current list and restrictions.
- `POD_SECURITY_GROUP_ENFORCING_MODE` (`strict` or `standard`) decides whether traffic between
  such pods and others also passes the node's security groups. The difference shows up in
  NodePort and kubelet-probe behaviour; read the page before choosing.

**IP exhaustion arithmetic.** Before any scale-out, per subnet:

```
needed = new nodes in this AZ × addresses each node will hold (pods + warm pool + ENI primaries)
fits   = needed <= AvailableIpAddressCount
```

and in prefix mode count free aligned `/28` blocks, not addresses. Do it per AZ: a node group
spread evenly over three subnets runs out in the **smallest** one first, and then the
autoscaler keeps trying that AZ.

```bash
aws ec2 describe-subnets --subnet-ids subnet-aaa subnet-bbb subnet-ccc \
  --query 'Subnets[].[SubnetId,AvailabilityZone,CidrBlock,AvailableIpAddressCount]' --output table
kubectl -n kube-system get ds aws-node -o json \
  | jq '.spec.template.spec.containers[] | select(.name=="aws-node") | .env'
```

### Cluster access: access entries, aws-auth and RBAC

An EKS `kubectl` call goes through three separate decisions:

1. **Authentication.** kubectl's exec plugin (`aws eks get-token`) turns your current IAM
   credentials into a short-lived token. EKS verifies it with STS and learns your IAM ARN.
   An assumed role shows up as `arn:aws:sts::ACCOUNT:assumed-role/ROLE/SESSION`; EKS maps
   it back to the role, `arn:aws:iam::ACCOUNT:role/ROLE`.
2. **Mapping** the IAM principal to a Kubernetes username and groups. No mapping: `error: You
   must be logged in to the server (Unauthorized)`, whatever your IAM permissions say. IAM
   policies like `eks:*` govern the **AWS API** (`describe-cluster`, `update-kubeconfig`),
   never what you can do inside the cluster.
3. **Authorization.** RBAC (and, with access entries, AWS-managed access policies) decides each
   request. A mapped principal without permission gets `Forbidden`, naming the user and verb.

So **Unauthorized means step 2, Forbidden means step 3**. And always check step 0 first:
`aws sts get-caller-identity`. On-call engineers with the wrong profile exported are a large
share of "my access broke".

**The two mapping mechanisms.**

- The **`aws-auth` ConfigMap** in `kube-system`: `mapRoles` and `mapUsers` entries giving each
  ARN a username and groups. It's YAML inside a string inside a ConfigMap, edited with cluster
  access: one bad edit can lock everyone out, and the fix needs the access you just broke.
  AWS has deprecated it.
- **Access entries**: the mapping is an object in the EKS API (`aws eks create-access-entry`),
  managed with IAM permissions, logged in CloudTrail, created by Terraform without cluster
  credentials. An entry has a `type` (`STANDARD` for people and pipelines; `EC2_LINUX`,
  `FARGATE_LINUX` and others for node roles) and either **Kubernetes groups** that your RBAC
  binds, or **access policies** associated with it, or both.

The cluster's `accessConfig.authenticationMode` decides which mechanism is read:

| Mode | Reads |
|---|---|
| `CONFIG_MAP` | only `aws-auth`; access entries are ignored |
| `API_AND_CONFIG_MAP` | both; for a principal in both, the access entry is used (as of 2026-12) |
| `API` | only access entries |

The change runs one way: `CONFIG_MAP` → `API_AND_CONFIG_MAP` → `API`, never back. Migrate by
switching to `API_AND_CONFIG_MAP`, creating entries for every mapping, checking each role
with `kubectl auth can-i`, emptying `aws-auth`, then switching to `API`.

**Access policies** are AWS-managed permission sets you associate with an entry, scoped to the
whole cluster or to a list of namespaces: `AmazonEKSClusterAdminPolicy`,
`AmazonEKSAdminPolicy`, `AmazonEKSEditPolicy`, `AmazonEKSViewPolicy` (and a few for specific
features). They're evaluated alongside RBAC: either can allow. A namespace-scoped policy
allows nothing outside its listed namespaces.

```bash
aws eks create-access-entry --cluster-name shop-prod-use1 \
  --principal-arn arn:aws:iam::111122223333:role/orders-dev --type STANDARD
aws eks associate-access-policy --cluster-name shop-prod-use1 \
  --principal-arn arn:aws:iam::111122223333:role/orders-dev \
  --policy-arn arn:aws:eks::aws:cluster-access-policy/AmazonEKSEditPolicy \
  --access-scope type=namespace,namespaces=orders,orders-staging
```

Rules that bite: an entry's Kubernetes groups can't start with `system:` (use
`AmazonEKSClusterAdminPolicy` instead of `system:masters`); group names must match RBAC
subjects character for character (`payments-deployers` is not `payments-deployer`); and set
`bootstrapClusterCreatorAdminPermissions=false` with explicit entries, so admin access
doesn't depend on whichever pipeline role created the cluster. In Terraform some
`access_config` changes force a new cluster; read the plan for `-/+` before applying.

GKE differs in one important way: there, **IAM and RBAC both authorize**: a project-level
role such as `roles/container.developer` grants in-cluster rights on its own. On EKS, IAM
only gets you through the door.

### Pod identity: which one, now

l02 covered how IRSA and EKS Pod Identity work and how to debug them. The platform decision,
briefly: Pod Identity for new workloads (no per-cluster OIDC provider, one role reusable across
clusters, session tags for ABAC); IRSA where Pod Identity isn't supported (check the current
restrictions, as of 2026-12, for Fargate and for SDK versions) and for the many add-ons and
charts that still document only IRSA. Both apply at pod creation, so a change needs a restart.
Add-ons themselves need roles: the VPC CNI's ENI permissions belong on its own service
account role, not the node role, so pods on the node don't inherit them.

### Managed add-ons and their versions

The core components run in your cluster with their own versions: `vpc-cni`, `coredns`,
`kube-proxy`, plus commonly `aws-ebs-csi-driver`, `eks-pod-identity-agent`, and the
observability add-ons below. As **EKS managed add-ons** they are installed and updated
through the EKS API, which knows which versions go with which Kubernetes version:

```bash
aws eks describe-addon-versions --addon-name coredns --kubernetes-version 1.33 \
  --query 'addons[].addonVersions[].[addonVersion,compatibilities[0].defaultVersion]' --output table
aws eks describe-addon --cluster-name shop-prod-use1 --addon-name coredns \
  --query 'addon.[addonVersion,status]'
aws eks describe-addon-configuration --addon-name vpc-cni --addon-version v1.20.1-eksbuild.1 \
  --query configurationSchema --output text | jq .   # what you may set
aws eks update-addon --cluster-name shop-prod-use1 --addon-name vpc-cni \
  --addon-version v1.20.1-eksbuild.1 --resolve-conflicts PRESERVE \
  --configuration-values '{"env":{"WARM_IP_TARGET":"2","MINIMUM_IP_TARGET":"10"}}'
```

(Version strings here are examples; use what `describe-addon-versions` returns.) Mechanism and
traps:

- An add-on version lists the cluster versions it's **compatible** with. Some must be updated
  **before** a control-plane upgrade (a VPC CNI that doesn't support the next version), others
  **after** (a `kube-proxy` for the new minor can't be installed until the control plane is
  there). The compatibility lists tell you which.
- Configuration belongs in `--configuration-values`. Hand edits (`kubectl set env ds/aws-node`)
  are changes EKS doesn't know about: the next update either overwrites them
  (`--resolve-conflicts OVERWRITE`) or fails on the conflict (`NONE`). `PRESERVE` keeps them,
  which also keeps the drift.
- Self-managed add-ons (installed from manifests or Helm) are entirely yours, including
  noticing that they're three versions behind.
- In EKS Auto Mode the core networking, DNS, storage and load-balancing components are run by
  AWS outside your cluster (l01); they don't appear in `kube-system` and you don't upgrade them.

### Karpenter: NodePools, EC2NodeClasses and consolidation

l01 introduced Karpenter as EKS's answer to GKE's ComputeClasses and node auto-provisioning.
In practice you run it through two kinds of object (`karpenter.sh/v1` and
`karpenter.k8s.aws/v1`, as of 2026-12):

- An **EC2NodeClass** says **how** to build a node on AWS: the node IAM role, the AMI
  (`amiSelectorTerms`, for example `alias: al2023@latest`), and subnets and security groups
  found by tag (`subnetSelectorTerms`, usually `karpenter.sh/discovery: CLUSTER`), plus
  kubelet settings and block devices.
- A **NodePool** says **what** may be launched and **when nodes may be taken away**:
  - `template.spec.requirements`: instance categories, families, sizes, architectures, zones,
    and `karpenter.sh/capacity-type` (`spot`, `on-demand`, `reserved` in recent versions).
  - `template.spec.taints` and labels, so only workloads that opt in land there.
  - `limits`: total CPU or memory the pool may own. At the limit Karpenter stops launching and
    pods stay Pending.
  - `weight`: when several pools fit a pod, the highest weight is tried first.
  - `disruption`: consolidation and budgets (below), and `template.spec.expireAfter`, the
    maximum node age before replacement.

**How it picks capacity.** For pending pods Karpenter collects their requests, node selectors,
affinities, tolerations and topology spread, intersects them with each NodePool's
requirements, and asks EC2 (CreateFleet) for the cheapest instance types that fit. When a pool
allows both **spot and on-demand, Karpenter uses Spot** when it can get it and falls back to
on-demand. So a pool that allows both is a Spot pool for every workload that doesn't say
otherwise. A single-replica stateful pod with no capacity-type selector will end up on Spot
and be interrupted. Put such workloads on an on-demand-only pool, or have them select
`karpenter.sh/capacity-type: on-demand`. Spot interruption warnings reach Karpenter through an
SQS queue fed by EventBridge rules; without that queue it learns of the interruption only when
the node disappears.

**Consolidation** is Karpenter removing or replacing nodes to cut cost:

- `consolidationPolicy: WhenEmptyOrUnderutilized` deletes empty nodes, and also deletes or
  replaces under-used ones when their pods fit elsewhere (or on a cheaper replacement).
  `WhenEmpty` only removes nodes with no workload pods: a batch pool with one small pod per
  node stays at 15% for ever.
- `consolidateAfter` is how long a node must be a candidate before acting; `Never` turns
  consolidation off.
- **Disruption budgets** cap how many nodes may be disrupted at once, optionally per reason
  (`Empty`, `Drifted`, `Underutilized`) and per schedule. A budget of `nodes: "0"` with
  `reasons: [Underutilized]` quietly turns off the cost-saving half of consolidation.
- Workloads can block it: a pod annotated `karpenter.sh/do-not-disrupt: "true"` pins its node,
  and a PodDisruptionBudget that allows zero evictions (`minAvailable` equal to replicas)
  blocks every voluntary disruption of its nodes. Karpenter emits `DisruptionBlocked` and
  `Unconsolidatable` events that say which.

**Drift.** When a NodePool or EC2NodeClass changes, or the AMI alias resolves to a newer
image, existing nodes **drift** and Karpenter replaces them, respecting budgets and PDBs. That
is how node OS patching and Kubernetes upgrades reach Karpenter nodes: an `al2023@latest` alias
picks up the AMI for the new control-plane version automatically. Pin the alias to a version
(`al2023@v20261118`) where you want to choose when nodes roll.

**Operational rules.** Karpenter can't host itself: run it (and CoreDNS) on a small managed
node group or Fargate. Don't run the cluster autoscaler against the same capacity. Requests
drive everything: missing or inflated requests mean wrong-sized nodes and wrong costs.

```bash
kubectl get nodepools,nodeclaims
kubectl get nodes -L karpenter.sh/nodepool,karpenter.sh/capacity-type,node.kubernetes.io/instance-type
kubectl get events -A --field-selector reason=DisruptionBlocked
```

### EKS upgrades, in order

l01 set the rules (one control-plane minor at a time, standard then extended support, no
auto-upgrades within support). The EKS runbook that follows from them:

1. **Pre-flight.** `aws eks list-insights --cluster-name C --filter categories=UPGRADE_READINESS`
   flags deprecated API use and other blockers per target version; an insight in `ERROR` is
   your first task. Also scan manifests and Helm releases for removed APIs, check every
   self-managed controller's supported versions, and find single-replica workloads and PDBs
   that allow no disruption.
2. **Add-ons that must move first:** any installed add-on version not compatible with the
   next version.
3. **Node groups that would fall outside the skew** your policy allows after the hop.
4. **Control plane** (`aws eks update-cluster-version`), wait for `ACTIVE`.
5. **Add-ons for the new version** (CoreDNS, kube-proxy, VPC CNI per the compatibility lists).
6. **Nodes:** managed node groups (`aws eks update-nodegroup-version`, which can only go to
   the control plane's version), self-managed groups (new launch template or new group), and
   Karpenter nodes (drift onto the new AMI).
7. Validate, then the next hop.

Leaving a cluster on an old version costs money: in extended support the control-plane price
is several times the standard rate (as of 2026-12: $0.60 versus $0.10 per cluster-hour; check
the pricing page). Setting `upgradePolicy.supportType=STANDARD` (possible only while the
version is still in standard support) makes EKS upgrade it at the end of standard support
instead of billing extended support. Treat any rollback feature with care: check the current
EKS docs before relying on it, and plan to fix forward.

### The AWS Load Balancer Controller: target type in depth

l03 mapped the controller to GKE's Gateway and NEGs. The target type decides more than the
hop count:

| | `instance` | `ip` |
|---|---|---|
| Targets registered | every node's NodePort | each pod's IP and port |
| Path | LB → any node → kube-proxy → pod (maybe another node, maybe another AZ) | LB → pod |
| Health checks | per node, on the NodePort | per pod, on its port |
| Client source IP | lost unless `externalTrafficPolicy: Local` | ALB: in `X-Forwarded-For`; NLB TCP: hidden unless client IP preservation or proxy protocol is on |
| Fargate | impossible (no node) | required |
| Security group to allow | LB → nodes on the NodePort range | LB → pods on the container port (node SG, or the pod's own with security groups for pods) |

What IP mode changes for rollouts: the load balancer now tracks individual pods, and a new pod
can become Ready in Kubernetes before the target group calls it healthy, so a fast rolling
update can briefly leave no healthy targets. The controller's **pod readiness gate** fixes
that: label the namespace `elbv2.k8s.aws/pod-readiness-gate-inject=enabled` and new pods are
Ready only once their target is healthy (the same idea as GKE's NEG readiness gate). On the
way out, the target group's **deregistration delay** (default 300 seconds) and the pod's
`preStop` sleep and termination grace period must agree: the pod has to keep serving until the
load balancer has stopped sending to it. IP mode also uses subnet addresses per pod in the
target group's view, which is one more reason the IP arithmetic above matters.

### Fargate: the limits that decide it

Fargate runs each pod in its own small VM, selected by a **Fargate profile** (namespace plus
optional labels). It's chosen for isolation or for bursty, short-lived work. Its limits decide
most designs (as of 2026-12, check the Fargate considerations page):

- no DaemonSets, so log and metric agents run as sidecars or through Fargate's built-in Fluent
  Bit (a ConfigMap named `aws-logging` in the namespace `aws-observability`, which must be
  spelled exactly that);
- no privileged containers, no `hostNetwork` or `hostPort`, no GPUs, no EBS volumes (EFS works);
- private subnets only, load balancers in `ip` mode only;
- sizes are rounded **up** from requests to the nearest supported vCPU and memory combination
  (the result is in the pod's `CapacityProvisioned` annotation): you pay for the rounding;
- a cold start of tens of seconds to a couple of minutes per pod;
- AWS patches the underlying hosts and evicts long-running pods to do it: run more than one
  replica with a PDB.

Fargate pods appear as one node each in `kubectl get nodes`, and the pod execution role needs
an access entry of type `FARGATE_LINUX`.

### Observability on EKS

What you get and what you add:

- **Control-plane logs** (`api`, `audit`, `authenticator`, `controllerManager`, `scheduler`)
  are off until you enable them per cluster. They go to a CloudWatch log group whose retention
  defaults to **never expire**; set one.
- **Container Insights**, through the `amazon-cloudwatch-observability` add-on: the CloudWatch
  agent and Fluent Bit as DaemonSets, giving node, pod and container metrics and container logs
  in CloudWatch, with a role (via Pod Identity) carrying `CloudWatchAgentServerPolicy`. Easy,
  and billed as custom metrics plus log ingestion, so not cheap at scale.
- **AWS Distro for OpenTelemetry (ADOT)**, as an add-on: an OpenTelemetry operator and
  collectors that scrape Prometheus endpoints and send metrics to Amazon Managed Service for
  Prometheus (writes are SigV4-signed), and traces to X-Ray or any OTLP backend. Pair it with
  kube-state-metrics for object state.
- Pick one primary home for pod and node metrics. Running Container Insights and Managed
  Prometheus side by side stores the same series twice.

The GKE equivalents are built in: Cloud Logging and Cloud Monitoring agents are part of the
cluster, and Google Cloud Managed Service for Prometheus can be turned on per cluster.
Module [12](../../12-observability/) covers the signals themselves.

## Try it

From this lesson's directory, using the challenge fixtures:

```bash
cd challenge/scenarios
# ENI and address limits for every instance type in the exercise
jq -r '.InstanceTypes[] | "\(.InstanceType)\t\(.Hypervisor)\tvCPU=\(.VCpuInfo.DefaultVCpus)\tENIs=\(.NetworkInfo.MaximumNetworkInterfaces)\tIPs/ENI=\(.NetworkInfo.Ipv4AddressesPerInterface)"' instance-types.json
# The CNI settings that matter, per scenario
for d in N0* I0*; do
  printf '%s ' "$d"
  jq -r '[.env[] | select(.name | test("PREFIX|WARM|MINIMUM|CUSTOM|POD_ENI")) | "\(.name)=\(.value)"] | join(" ")' "$d/aws-node.json"
done
# Which access mode each access scenario's cluster is in, and who the caller really is
for d in A0*; do
  echo "$d $(jq -r .cluster.accessConfig.authenticationMode $d/cluster.json) $(jq -r .Arn $d/caller-identity.json)"
done
```

Before reading the outputs, write the max-pods formula for an `m5.large` in each CNI mode and
compute it. Then predict which access scenarios fail at mapping (Unauthorized) and which at
authorization (Forbidden) from the tickets' error text alone.

If you have an EKS cluster, compare with the real thing:

```bash
kubectl get nodes -o custom-columns=NAME:.metadata.name,TYPE:.metadata.labels.node\\.kubernetes\\.io/instance-type,PODS:.status.allocatable.pods
aws eks list-access-entries --cluster-name CLUSTER
aws eks list-insights --cluster-name CLUSTER
```

## Common mistakes

- **Sizing subnets by pod count.** The warm pool holds addresses for pods that don't exist yet;
  with the default settings a node can hold twice its pods' addresses.
- **Raising `maxPods` without prefix delegation** (or enabling prefix delegation without
  raising it): pods stuck in `ContainerCreating` with `failed to assign an IP address`, or
  nodes that waste the new capacity.
- **Trusting `AvailableIpAddressCount` in prefix mode.** Prefixes need free aligned `/28`
  blocks; a fragmented subnet fails with plenty of free addresses.
- **Creating access entries on a `CONFIG_MAP` cluster** and wondering why nothing changed.
- **Debugging RBAC for an Unauthorized error.** Unauthorized is the mapping; check
  `get-caller-identity`, then the entry.
- **Group name typos between entries and RoleBindings.** Silent until someone gets `Forbidden`.
- **One NodePool allowing Spot for everything**, then a singleton on Spot; or a cost-cutting
  PR that drops `spot` from the batch pool.
- **Consolidation that never happens** because of `WhenEmpty`, a zero budget, a
  `do-not-disrupt` annotation or an over-strict PDB. Look for `DisruptionBlocked` events.
- **Upgrading the control plane and forgetting add-ons**, or trying to update kube-proxy for
  the new minor before the control plane is there.
- **`kubectl set env` on a managed add-on**, overwritten at the next update.
- **IP-mode targets without the readiness gate** and with a 300-second deregistration delay
  but a 30-second grace period: 5xx on every rollout.
- **Fargate for a workload that needs a DaemonSet agent** or EBS.

## AWS ↔ GCP

| | EKS | GKE |
|---|---|---|
| Pod addresses | VPC CNI: secondary IPs or `/28` prefixes on node ENIs, warm pool | VPC-native alias ranges, a fixed block per node from max pods |
| Pod density limit | ENIs × addresses per type (or prefixes), kubelet `maxPods` | `--max-pods-per-node`, default 110 |
| Pods in a separate range | custom networking + `ENIConfig` | additional pod ranges per node pool |
| Security groups per pod | security groups for pods (branch ENIs) | none; NetworkPolicy, firewall rules by tag or secure tag |
| Who can use the cluster | access entries (or `aws-auth`) map IAM → user/groups; RBAC and access policies authorize | IAM **and** RBAC both authorize; RBAC with Google Groups |
| Pod cloud identity | Pod Identity, IRSA | Workload Identity Federation |
| Core components | managed add-ons you version and update (or Auto Mode) | managed by GKE with the cluster version |
| Flexible node provisioning | Karpenter NodePools + EC2NodeClass | ComputeClasses, node auto-provisioning |
| Consolidation | Karpenter consolidation and budgets | cluster autoscaler profile, ComputeClass active migration |
| Upgrade pre-checks | upgrade insights | deprecation insights |
| LB to pods | ALB/NLB `ip` targets + pod readiness gate | NEGs + NEG readiness gate |
| Serverless pods | Fargate (profiles, per-pod VM) | Autopilot (per-pod billing, nodes hidden) |
| Container metrics and logs | Container Insights add-on, or ADOT → Managed Prometheus | Cloud Logging/Monitoring built in, Managed Service for Prometheus |

## Check yourself

1. An `m5.xlarge` (4 ENIs, 15 addresses each) runs custom networking without prefix
   delegation. What's its max pods, and why is it lower than without custom networking?
2. A node group of `m5.large` runs 10 pods per node with default CNI settings. How many subnet
   addresses does each node hold, and what two settings would reduce that?
3. An engineer gets `Unauthorized`; another gets `Forbidden`. What's the first command you run
   for each?
4. A NodePool allows `spot` and `on-demand`. Which does Karpenter launch for a pod with no
   capacity-type selector, and what do you do about a pod that must not be interrupted?
5. Name four things that stop Karpenter consolidating an under-used node.
6. Why must some add-ons be updated before a control-plane upgrade and others after?
7. What does the pod readiness gate fix in IP mode, and what else must agree with it on the
   way out?

<details>
<summary>Answers</summary>

1. `(4 − 1) × (15 − 1) + 2 = 44`. The primary ENI stays in the node's subnet and no longer
   hosts pods, so one ENI's worth of pod addresses is lost. Prefix delegation recovers it.
2. 10 pods need two ENIs (9 pod addresses each), plus one spare ENI for `WARM_ENI_TARGET=1`:
   three ENIs × 10 addresses = 30. Setting `WARM_IP_TARGET` (and `MINIMUM_IP_TARGET`) holds a
   few addresses instead of a whole ENI; prefix delegation changes the unit entirely.
3. Both: `aws sts get-caller-identity` (are they who they think?). Then for Unauthorized, the
   cluster's authentication mode and the access entry (or `aws-auth`) for that role; for
   Forbidden, `kubectl auth can-i` and the RBAC bindings or access policies for the mapped
   groups.
4. Spot, when available. Give it an on-demand-only NodePool (tainted or selected), or have it
   select `karpenter.sh/capacity-type: on-demand`, and a PDB.
5. `consolidationPolicy: WhenEmpty`, `consolidateAfter: Never`, a disruption budget of zero
   for `Underutilized`, a pod with `karpenter.sh/do-not-disrupt: "true"`, a PDB allowing no
   evictions (and pods that fit nowhere else).
6. Compatibility runs in both directions: an old add-on may not support the next version, so
   it moves first; an add-on built for the new minor isn't compatible with the old control
   plane, so it moves after. `describe-addon-versions` lists which.
7. A pod counts as Ready only when its target is healthy, so a rollout can't remove old pods
   before new ones receive traffic. On the way out the deregistration delay, the `preStop`
   sleep and the termination grace period must cover the time the load balancer still sends
   to the pod.

</details>

## The challenge

[challenge/README.md](challenge/README.md): offline. Eighteen EKS tickets as real-shaped CLI
output: compute max pods and IP needs exactly, find the access-entry or RBAC break, find the
Karpenter setting that blocks consolidation or buys the wrong capacity; then write an ordered
upgrade plan that `verify.sh` plays against the rules.

## Further reading

- *Mastering Elastic Kubernetes Service on AWS*, 2nd ed. (Orr): ch 6 (access, aws-auth and
  access entries), ch 7 (VPC CNI, prefix delegation, custom networking), ch 8 (worker nodes,
  AMIs, NodeConfig), ch 9 (Auto Mode), ch 10 (advanced networking), ch 12 (upgrades),
  ch 18 (load balancing), ch 19 (Fargate), ch 23 (observability), ch 24 (scaling, Karpenter).
- VPC CNI configuration (warm pool variables, prefix delegation):
  <https://github.com/aws/amazon-vpc-cni-k8s#cni-configuration-variables>
- EKS best practices, IP address management and prefix mode:
  <https://docs.aws.amazon.com/eks/latest/best-practices/ip-opt.html>
- Prefix delegation: <https://docs.aws.amazon.com/eks/latest/userguide/cni-increase-ip-addresses.html>
- Custom networking: <https://docs.aws.amazon.com/eks/latest/userguide/cni-custom-network.html>
- Security groups for pods (version-sensitive, as of 2026-12):
  <https://docs.aws.amazon.com/eks/latest/userguide/security-groups-for-pods.html>
- Subnet CIDR reservations: <https://docs.aws.amazon.com/vpc/latest/userguide/subnet-cidr-reservation.html>
- Access entries: <https://docs.aws.amazon.com/eks/latest/userguide/access-entries.html>
- Access policies: <https://docs.aws.amazon.com/eks/latest/userguide/access-policies.html>
- Managed add-ons: <https://docs.aws.amazon.com/eks/latest/userguide/eks-add-ons.html>
- Upgrade insights: <https://docs.aws.amazon.com/eks/latest/userguide/cluster-insights.html>
- Updating a cluster and extended support:
  <https://docs.aws.amazon.com/eks/latest/userguide/update-cluster.html>
- Karpenter NodePools and disruption (version-sensitive, as of 2026-12):
  <https://karpenter.sh/docs/concepts/nodepools/> and <https://karpenter.sh/docs/concepts/disruption/>
- AWS Load Balancer Controller, target types and pod readiness gate:
  <https://kubernetes-sigs.github.io/aws-load-balancer-controller/latest/deploy/pod_readiness_gate/>
- Fargate considerations: <https://docs.aws.amazon.com/eks/latest/userguide/fargate.html>
- Container Insights on EKS:
  <https://docs.aws.amazon.com/AmazonCloudWatch/latest/monitoring/Container-Insights-setup-EKS-addon.html>
- ADOT on EKS: <https://aws-otel.github.io/docs/getting-started/adot-eks-add-on>
