# l07 Cloud networking for Kubernetes

By the end you can lay out the address space for a set of GKE or EKS clusters so they never
run out of IPs and never collide, explain how traffic from a cloud load balancer reaches a
pod, and review a cluster's network design (private nodes, NAT, shared networks, private
endpoints) for the mistakes that are expensive to undo.

## Why it matters on a platform team

Cluster networking decisions are the hardest ones to change later. A pod range that's too
small caps how far a cluster can scale; a range that overlaps a peered network or the office
VPN breaks connectivity in ways that only show up as timeouts; a public control-plane endpoint
fails the security review. A platform team running clusters in several regions owns an IP
plan, encodes it in Terraform, and reviews every new cluster against it.

## Concepts

### The building blocks

Every cloud gives you the same pieces under different names:

- A **VPC** (virtual private cloud): your private network. **AWS VPCs are regional**; a
  **GCP VPC is global**, with regional subnets inside it, so one GCP VPC can span every
  region you use.
- **Subnets** carved from it. An AWS subnet lives in one availability zone; a GCP subnet
  spans all the zones of its region.
- **Routes** and **firewalls**: AWS security groups (stateful, attached to network
  interfaces) and network ACLs (stateless, attached to subnets); GCP VPC firewall rules
  (stateful, targeted by network tag or service account) and hierarchical firewall policies
  set at the organization or folder level.
- **NAT** for private machines to reach the internet: an AWS NAT gateway in a public subnet,
  or GCP **Cloud NAT** (configured on a Cloud Router, no machines to run).
- **Load balancers** at L4 and L7.

On top of these, a Kubernetes cluster needs three kinds of address: one per **node**, one per
**pod**, and one per **Service** (ClusterIP). How the cloud provides pod addresses is the
design decision that shapes everything else.

### Pod addresses: overlay or routable

- **Overlay / NAT**: pods get addresses from a private range only the cluster knows about.
  Traffic leaving a node is translated to the node's IP. Cheap in VPC address space, but the
  rest of the network sees only node IPs: cloud firewalls and load balancers can't target a
  pod, and flow logs can't tell pods apart. (Flannel on k3s works like this.)
- **Routable (VPC-native)**: pods get real VPC addresses. Load balancers can send straight to
  pods, firewall rules and flow logs see pod IPs, and peered or on-prem networks can reach
  pods directly. The price is address space: every pod a node *might* run needs an address
  reserved for it, and those ranges must not collide with anything you will ever connect to.

GKE (VPC-native) and EKS (VPC CNI) both default to routable pod IPs. That's why IP planning is
a real job on both.

### GKE: VPC-native clusters and alias IP ranges

A VPC-native GKE cluster uses one subnet with three ranges:

| Range | Holds | Where it comes from |
|---|---|---|
| **primary range** | node IPs | the subnet's main CIDR |
| **pod range** | pod IPs | a **secondary range** on the subnet |
| **service range** | ClusterIPs | another secondary range (or a GKE-managed range) |

Each node is given an **alias IP range**: a slice of the pod range routed to that node by
the VPC itself, with no per-node routes to manage. The sizing rules:

- **Nodes from the primary range:** a subnet of prefix `/S` holds `2^(32-S) - 4` nodes,
  because Google reserves four addresses in every primary range. A `/24` holds 252 nodes; a
  `/23`, 508.
- **Per-node pod block:** GKE gives each node a block with **at least twice** as many
  addresses as its maximum pods, rounded up to a power of two. The spare half lets a pod's
  address stay unused for a while after the pod is deleted, so a new pod doesn't inherit an
  address that something still has cached.

  | max pods per node | per-node block |
  |---|---|
  | 8 | /28 (16) |
  | 9-16 | /27 (32) |
  | 17-32 | /26 (64) |
  | 33-64 | /25 (128) |
  | 65-128 (default 110) | /24 (256) |

- **Nodes from the pod range:** `2^(per-node prefix - pod range prefix)`. A `/18` pod range
  with 110 max pods (a `/24` per node) holds `2^(24-18) = 64` nodes, **whatever the primary
  range says**. The pod range is usually the binding limit. Lowering max pods per node is the
  cheapest way to fit more nodes into the same range.
- **Services:** the service range only needs one address per Service. Newer GKE versions
  can use a Google-managed range (`34.118.224.0/20`) so you don't spend your own space on it.

Worked example: 500 nodes at 110 pods. Primary: 500 + 4 = 504 addresses, so a `/23`. Pods:
500 nodes x 256 = 128,000 addresses, so a `/15` (131,072). In practice choose a `/14` so the
cluster can grow and surge-upgrade without hitting the wall.

If you do hit the wall, GKE can add **additional pod ranges** to new node pools
(discontiguous multi-pod CIDR). It's a relief valve, not a plan: every extra range is another
thing for firewalls and peers to know about.

### Planning ranges across many clusters

A platform with clusters in several regions and environments needs one plan:

- Pick a **supernet** per platform (say a `/14` or a `/12` from `10.0.0.0/8`) and carve
  everything from it, so firewall rules and routes can refer to one block.
- List every range you can't use: peered VPCs, on-prem networks over VPN or Interconnect,
  partner networks, office VPN pools. **Overlap with any of them is silent**: packets for the
  overlapping addresses go to whichever route is more specific, and the symptom is timeouts.
- Size each cluster for its maximum, not its launch size. Ranges are cheap to reserve and
  expensive to change.
- Allocate big blocks first, each aligned on its own size. A `/16` must start on a `/16`
  boundary, so leaving small ranges scattered across the space can make a large block
  impossible to place later.
- Record the plan as code (Terraform locals or a data file), not a spreadsheet.

When RFC 1918 space runs short, GKE also supports non-RFC 1918 ranges for pods, such as
`100.64.0.0/10` (shared address space) or privately used public ranges, as long as nothing
you connect to uses them.

### Private clusters, authorized networks and Cloud NAT

- **Private nodes**: nodes get no public IPs. They reach the internet only through Cloud NAT
  (or a proxy), and reach Google APIs through Private Google Access.
- **The control-plane endpoint** can be public, private, or both. Older private clusters
  connect the control plane to your VPC through VPC peering and need a `/28` you choose for it
  (`master_ipv4_cidr_block`), which must not overlap anything. Newer clusters connect it with
  Private Service Connect instead.
- **Authorized networks** restrict which source ranges may reach the control-plane endpoint
  (your CI runners, your VPN). They control who can talk to the **API server**; they don't
  filter traffic to pods or from nodes.
- **Cloud NAT** gives private nodes and pods outbound internet access (pulling public images,
  calling SaaS APIs) without public IPs. Each NAT IP offers a limited number of source ports,
  so busy clusters can run out of NAT ports: the symptom is intermittent outbound connection
  failures, and Cloud NAT logs and metrics show dropped allocations.

### Shared VPC and Private Service Connect

- **Shared VPC**: a central **host project** owns the VPC and its subnets; **service
  projects** (one per team or environment) create clusters and VMs in those subnets. The
  network team keeps control of ranges, routes and firewalls; app teams keep their own
  projects, IAM and billing. This is the usual enterprise GCP layout.
- **Private Service Connect (PSC)**: publish one service from a producer VPC so consumers in
  other VPCs reach it on an address in **their own** network. Unlike peering, it doesn't join
  the two networks and works even if their ranges overlap. Google uses it for managed
  services (Cloud SQL, the GKE control plane); you can use it for your own.

### EKS: the VPC CNI

On EKS the default plugin, the **Amazon VPC CNI**, gives every pod a real VPC address as a
secondary IP on one of the node's **ENIs** (elastic network interfaces). A daemon on each node
(`ipamd`) keeps a warm pool of ENIs and IPs ready so new pods start quickly.

- **Pods per node are capped by the instance type**: each type supports a fixed number of
  ENIs and IPv4 addresses per ENI, and the first address of each ENI belongs to the ENI
  itself. The classic formula is `ENIs x (IPs per ENI - 1) + 2` (the `+2` covers pods on the
  host network, such as the CNI and kube-proxy). An `m5.large` (3 ENIs, 10 addresses each)
  gets `3 x 9 + 2 = 29` pods, DaemonSets included.
- **Prefix delegation** (`ENABLE_PREFIX_DELEGATION=true` on Nitro instances) assigns a
  `/28` prefix (16 addresses) to each ENI slot instead of one address, so the same
  instance can host far more pods. AWS's guidance then caps max pods by instance size (110 for
  instances with fewer than 30 vCPUs, 250 above) rather than by IPs.
- **Subnet exhaustion**: every pod uses a subnet address, and the warm pool holds spares.
  Big clusters in `/24` subnets run out; pods then stick in `ContainerCreating` with
  "failed to assign an IP address" errors. Fixes: bigger subnets, prefix delegation (which
  also needs contiguous free `/28`s in the subnet), **custom networking** (pods in separate
  subnets, often from a secondary VPC CIDR like `100.64.0.0/16`, via `ENIConfig`), or an IPv6
  cluster.
- **Security groups for pods**: with the VPC CNI's branch-ENI feature, a pod can carry its
  own AWS security group, different from the node's. Then an RDS database's security group can
  allow "the payments pods" instead of "every node". Standard NetworkPolicy can't do that,
  because RDS isn't a pod.

### Getting traffic in: cloud load balancers and pods

A cloud load balancer can send traffic to a cluster in two ways:

- **To nodes** (AWS `instance` targets; GCP instance groups): the LB picks a node and hits the
  Service's **NodePort**; kube-proxy forwards, possibly to a pod on another node. One extra
  hop, source NAT hides the client IP (unless `externalTrafficPolicy: Local`), and the LB's
  health checks see nodes, not pods.
- **To pods** (AWS `ip` targets; GCP **container-native load balancing** with **NEGs**,
  network endpoint groups of pod IP:port): the LB sends straight to ready pods. No extra hop,
  per-pod health checks, accurate balancing. Needs routable pod IPs. It is the default for
  GKE Ingress and Gateway on VPC-native clusters, and the only option for pods on EKS
  **Fargate**, which have no node to target.

On EKS the **AWS Load Balancer Controller** creates an **ALB** (L7) for an Ingress (class
`alb`) and an **NLB** (L4) for a `type: LoadBalancer` Service, with
`alb.ingress.kubernetes.io/target-type: ip` or `instance`. On GKE, Ingress and Gateway
create Google Cloud Application Load Balancers, and `type: LoadBalancer` creates passthrough
Network Load Balancers (internal ones with `networking.gke.io/load-balancer-type: "Internal"`).

**Health checks need a firewall hole.** Google's health-check probers don't come from your
network. Current Google documentation lists `35.191.0.0/16` as the IPv4 source for health
checks of Application Load Balancers, proxy Network Load Balancers and internal passthrough
Network Load Balancers (external passthrough Network Load Balancers use additional ranges).
Older guides and many existing firewall rules also list `130.211.0.0/22`; check the current
health-check page when you write the rule. With NEGs the probes go to the **pods' port**, so
the VPC firewall must allow those ranges to the pod range on the serving port, and a
default-deny NetworkPolicy (l06) must allow them too. A forgotten rule shows up as every
backend `UNHEALTHY` and a 502 from the load balancer, while the pods are fine.

## Try it

**1. Do the GKE math with Python's `ipaddress` module.**

```bash
python3 - <<'EOF'
import ipaddress, math

def per_node_prefix(max_pods):
    return 32 - math.ceil(math.log2(2 * max_pods))

primary = ipaddress.ip_network("10.20.0.0/22")
pods = ipaddress.ip_network("10.24.0.0/14")
max_pods = 110
print("nodes by primary range:", primary.num_addresses - 4)
print("per-node pod block: /%d" % per_node_prefix(max_pods))
print("nodes by pod range:", 2 ** (per_node_prefix(max_pods) - pods.prefixlen))
print("overlap with 10.24.128.0/20?", pods.overlaps(ipaddress.ip_network("10.24.128.0/20")))
print("the /16 blocks in 10.64.0.0/14:", [str(n) for n in ipaddress.ip_network("10.64.0.0/14").subnets(new_prefix=16)])
EOF
```

Expect 1020 nodes from the primary range, `/24` per node, 1024 nodes from the pod range,
and `True` for the overlap.

**2. Read a GKE network in Terraform.** This defines a custom-mode VPC, a subnet with pod and
service secondary ranges, Cloud NAT, a health-check firewall rule and a private VPC-native
cluster with authorized networks. Save it as `gke/main.tf`:

```hcl
terraform {
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 6.0"
    }
  }
}

variable "project_id" { type = string }
variable "region" {
  type    = string
  default = "europe-west1"
}

resource "google_compute_network" "platform" {
  project                 = var.project_id
  name                    = "platform"
  auto_create_subnetworks = false # custom mode: you choose every range
}

resource "google_compute_subnetwork" "gke" {
  project       = var.project_id
  name          = "gke-${var.region}"
  region        = var.region
  network       = google_compute_network.platform.id
  ip_cidr_range = "10.20.0.0/22" # nodes: 1024 - 4 reserved = 1020 nodes

  secondary_ip_range {
    range_name    = "pods"
    ip_cidr_range = "10.24.0.0/14" # 110 pods/node -> /24 per node -> 1024 nodes
  }
  secondary_ip_range {
    range_name    = "services"
    ip_cidr_range = "10.20.16.0/20"
  }
  private_ip_google_access = true
}

resource "google_compute_router" "nat" {
  project = var.project_id
  name    = "nat-${var.region}"
  region  = var.region
  network = google_compute_network.platform.id
}

resource "google_compute_router_nat" "nat" {
  project                            = var.project_id
  name                               = "nat-${var.region}"
  router                             = google_compute_router.nat.name
  region                             = var.region
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "ALL_SUBNETWORKS_ALL_IP_RANGES"
}

# Let Google's health-check probers reach pods behind container-native LBs.
resource "google_compute_firewall" "lb_health_checks" {
  project       = var.project_id
  name          = "allow-lb-health-checks"
  network       = google_compute_network.platform.id
  direction     = "INGRESS"
  source_ranges = ["35.191.0.0/16"]
  allow {
    protocol = "tcp"
  }
}

resource "google_container_cluster" "eu" {
  project    = var.project_id
  name       = "platform-${var.region}"
  location   = var.region
  network    = google_compute_network.platform.id
  subnetwork = google_compute_subnetwork.gke.id

  networking_mode           = "VPC_NATIVE"
  default_max_pods_per_node = 110
  ip_allocation_policy {
    cluster_secondary_range_name  = "pods"
    services_secondary_range_name = "services"
  }

  private_cluster_config {
    enable_private_nodes    = true
    enable_private_endpoint = false
    master_ipv4_cidr_block  = "10.20.32.0/28"
  }
  master_authorized_networks_config {
    cidr_blocks {
      cidr_block   = "203.0.113.0/24" # your CI runners / VPN egress
      display_name = "ci-and-vpn"
    }
  }

  datapath_provider   = "ADVANCED_DATAPATH" # Dataplane V2: enforces NetworkPolicy
  initial_node_count  = 0                   # node pools are separate resources
  deletion_protection = false
  resource_labels = {
    course = "platform-engineering"
  }
}
```

Validate it without a cloud account (this downloads the provider, applies nothing):

```bash
cd gke
terraform init -backend=false
terraform validate
```

`terraform plan` would need credentials and a project; don't apply it outside a sandbox
project.

**3. The EKS side.** A VPC with node subnets tagged for internal load balancers, and a
secondary CIDR from `100.64.0.0/16` for pod subnets (VPC CNI custom networking). Save it as
`aws/main.tf` and validate it the same way:

```hcl
terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
  }
}

provider "aws" {
  region = "eu-west-1"
}

resource "aws_vpc" "platform" {
  cidr_block           = "10.80.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "platform", course = "platform-engineering" }
}

# A second, non-routable-elsewhere range just for pods (VPC CNI custom networking).
resource "aws_vpc_ipv4_cidr_block_association" "pods" {
  vpc_id     = aws_vpc.platform.id
  cidr_block = "100.64.0.0/16"
}

locals {
  azs = ["eu-west-1a", "eu-west-1b", "eu-west-1c"]
}

resource "aws_subnet" "nodes" {
  count             = length(local.azs)
  vpc_id            = aws_vpc.platform.id
  availability_zone = local.azs[count.index]
  cidr_block        = cidrsubnet(aws_vpc.platform.cidr_block, 4, count.index) # three /20s
  tags = {
    Name                              = "nodes-${local.azs[count.index]}"
    "kubernetes.io/role/internal-elb" = "1" # LB controller puts internal LBs here
    course                            = "platform-engineering"
  }
}

resource "aws_subnet" "pods" {
  count             = length(local.azs)
  vpc_id            = aws_vpc_ipv4_cidr_block_association.pods.vpc_id
  availability_zone = local.azs[count.index]
  cidr_block        = cidrsubnet(aws_vpc_ipv4_cidr_block_association.pods.cidr_block, 2, count.index) # /18 each
  tags = {
    Name   = "pods-${local.azs[count.index]}"
    course = "platform-engineering"
  }
}
```

**4. (Optional, with an AWS account configured.)** Look up an instance type's ENI limits and
compute its default max pods:

```bash
aws ec2 describe-instance-types --instance-types m5.large \
  --query 'InstanceTypes[0].NetworkInfo.[MaximumNetworkInterfaces,Ipv4AddressesPerInterface]'
```

## Common mistakes

- **Sizing the pod range for today's nodes.** The cluster autoscaler stops at the pod
  range's limit, and node pools fail to scale with an IP-space error even though the primary
  range has room.
- **Forgetting the per-node doubling.** 110 pods per node uses a `/24` (256), not 110
  addresses. Plans that multiply nodes by max pods come out at half the size they need.
- **Overlapping a peered or on-prem range.** Peering creation fails if subnet ranges
  overlap; worse, an overlap with something reached over VPN just black-holes traffic for
  those addresses.
- **Health-check ranges missing from the firewall** (or from NetworkPolicy, with NEGs): every
  backend unhealthy, `502` from the LB, pods healthy.
- **Small EKS subnets with the default warm pool.** Pods stuck in `ContainerCreating` with
  IP assignment errors from the CNI.
- **Public control-plane endpoint open to `0.0.0.0/0`.** Use a private endpoint or authorized
  networks.
- **Cloud NAT port exhaustion** under many outbound connections to the same destination:
  intermittent connect timeouts that come and go with load.

## AWS ↔ GCP

| | AWS | GCP |
|---|---|---|
| Network scope | VPC per region; subnet per AZ | global VPC; subnet per region |
| Pod IPs | VPC CNI: secondary IPs or `/28` prefixes on ENIs | VPC-native: alias IP ranges from a secondary range |
| Pod-density limit | ENIs x IPs per instance type (or prefix delegation) | per-node block from max pods; pod range size |
| Extra pod address space | custom networking with a secondary VPC CIDR | additional pod ranges; non-RFC 1918 ranges |
| Private egress | NAT gateway | Cloud NAT |
| Centrally managed network | AWS RAM shared subnets, Transit Gateway | Shared VPC |
| Private access to one service | PrivateLink (endpoint services) | Private Service Connect |
| L7 to pods | ALB with `ip` targets (AWS Load Balancer Controller) | container-native LB with NEGs |
| Pod-level cloud firewalling | security groups for pods | firewall rules on pod ranges; network policy |

## Check yourself

1. A GKE subnet has a `/22` primary range and a `/18` pod range, and the node pool uses 110
   max pods. How many nodes can the cluster reach, and which range limits it?
2. Why does GKE reserve twice the max pods per node?
3. You need 200 nodes at 64 max pods per node. What is the smallest pod range?
4. What does an authorized network restrict, and what doesn't it restrict?
5. Why can Private Service Connect work between two VPCs whose ranges overlap, when peering
   can't?
6. Your GKE Ingress backends are all `UNHEALTHY` but the pods answer fine through
   `kubectl port-forward`. Name the two places a missing allow would cause this.

<details>
<summary>Answers</summary>

1. 64 nodes. The primary range allows 1020, but a `/18` pod range split into `/24`s per node
   gives `2^(24-18) = 64`. The pod range limits it.
2. So the node has spare addresses and doesn't have to hand a just-freed pod IP straight to a
   new pod; there's always slack during pod churn.
3. 64 max pods needs a `/25` (128 addresses) per node: 200 x 128 = 25,600 addresses, so a
   `/17` (32,768). A `/18` (16,384) is too small.
4. Which source ranges may reach the cluster's control-plane (API server) endpoint. It doesn't
   filter traffic to or from nodes and pods, and doesn't affect load balancers.
5. PSC doesn't join the networks. The consumer gets an endpoint address in its own range,
   and traffic to it is translated to the producer's service, so the two networks never need
   to route to each other's ranges.
6. The VPC firewall (Google's health-check source ranges must reach the pod IPs on the
   serving port) and, if the namespace is default-deny, a NetworkPolicy ingress allow for
   those same ranges.

</details>

## The challenge

[challenge/README.md](challenge/README.md): offline, no cloud account. Produce a
non-overlapping IP plan for three regional GKE clusters inside one supernet, around peered and
on-prem ranges, optionally as a tool that plans any requirements file, and answer a design
review.

## Further reading

- *Networking and Kubernetes* (Strong & Lancey), ch. 6 "Kubernetes and Cloud Networking"
  (AWS, GCP and Azure networking; EKS, GKE and AKS; the VPC CNI and VPC-native clusters).
- GKE VPC-native clusters and IP address planning:
  <https://cloud.google.com/kubernetes-engine/docs/concepts/alias-ips>
- GKE max pods per node and per-node ranges:
  <https://cloud.google.com/kubernetes-engine/docs/how-to/flexible-pod-cidr>
- GKE network isolation (private nodes, control-plane access, authorized networks):
  <https://cloud.google.com/kubernetes-engine/docs/concepts/network-isolation>
- Cloud NAT: <https://cloud.google.com/nat/docs/overview>
- Shared VPC: <https://cloud.google.com/vpc/docs/shared-vpc>
- Private Service Connect: <https://cloud.google.com/vpc/docs/private-service-connect>
- Container-native load balancing:
  <https://cloud.google.com/kubernetes-engine/docs/concepts/container-native-load-balancing>
- Health check probe ranges and firewall rules:
  <https://cloud.google.com/load-balancing/docs/health-check-concepts>
- Amazon VPC CNI: <https://docs.aws.amazon.com/eks/latest/userguide/managing-vpc-cni.html>
- Prefix delegation: <https://docs.aws.amazon.com/eks/latest/userguide/cni-increase-ip-addresses.html>
- Custom networking: <https://docs.aws.amazon.com/eks/latest/userguide/cni-custom-network.html>
- Security groups for pods:
  <https://docs.aws.amazon.com/eks/latest/userguide/security-groups-for-pods.html>
- AWS Load Balancer Controller: <https://kubernetes-sigs.github.io/aws-load-balancer-controller/>
- Terraform `google_container_cluster`:
  <https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/container_cluster>
