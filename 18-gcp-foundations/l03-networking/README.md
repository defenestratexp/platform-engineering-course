# l03 Networking: VPCs, firewalls, Shared VPC and VPC Service Controls

By the end you can sketch a GCP network from the VPC down to a pod's address, predict which
firewall rule or policy decides a connection, explain what a Shared VPC host and service
project each own, reach Google APIs from private workloads, and debug the classic "IAM allows
it, so why is my API call denied?" from VPC Service Controls.

## Why it matters on a platform team

On a GKE platform the network is shared by every team, built once, and painful to change: a
pod range that's too small, a firewall policy attached to the wrong folder or a perimeter that
blocks the CI system becomes an outage for many teams at once. Networking tickets are also
where GCP differs most from AWS, so intuition carried over from VPCs and security groups is
often wrong in ways that matter.

This lesson is the GCP network itself. Pod and service ranges for GKE are in
[06 l07](../../06-kubernetes-networking/l07-cloud-networking/) (sizing) and the control plane
and load balancers in [09 l03](../../09-managed-kubernetes-cloud/l03-gke-networking-and-lbs/);
they aren't repeated here.

## Concepts

### Global VPC, regional subnets

A **VPC network** is a global resource in one project. Its **subnets** are regional, each a
primary IPv4 range plus optional secondary ranges (GKE pods and services use those). Routes
and firewall rules belong to the network, not to a region. So one VPC can span every region
you use with no peering and no transit gateway; a VM in `us-central1` reaches one in
`europe-west1` on internal IPs by default.

- **Custom mode** networks: you create every subnet and choose its ranges. Use it.
- **Auto mode** networks: one subnet per region from a fixed block (`10.128.0.0/9`), the same
  block in every auto network, so two of them always overlap. The `default` network every new
  project gets is auto mode with permissive firewall rules; `compute.skipDefaultNetworkCreation`
  (l02) stops that.
- A subnet's primary range can be expanded, never shrunk. Changing a range in Terraform
  usually means replacing the subnet and everything in it. Plan once ([06 l07](../../06-kubernetes-networking/l07-cloud-networking/)).

**Routes**: each subnet gets a system route; a default route sends `0.0.0.0/0` to the
default internet gateway; custom static routes and dynamic routes (Cloud Router, BGP over VPN
or Interconnect) add the rest. **VPC peering** joins two networks' subnet routes, is not
transitive, and refuses overlapping ranges. **Private Service Connect** publishes a single
service into another network instead, and tolerates overlap.

### Firewall rules: stateful, distributed, per VM

GCP firewalls are not appliances. Every rule is enforced at each VM's network interface by
the host, statefully: allow the connection's first packet and the replies are allowed.
A **VPC firewall rule** has:

| Field | Meaning |
|---|---|
| direction | `INGRESS` (filters on source) or `EGRESS` (filters on destination) |
| priority | 0-65535, **lower number wins** |
| action | allow or deny |
| target | which VMs the rule *applies to*: all, network tags, or service accounts |
| source / destination | IP ranges (plus source tags or service accounts for ingress) |
| protocols and ports | `tcp:5432`, `all` |

Evaluation for one VM and one direction: of all enabled rules that match, the one with the
**lowest priority number** decides; at equal priority **deny beats allow**. If none match,
two **implied rules** apply: deny all ingress, allow all egress. A few things are fixed
regardless of rules: traffic to the metadata server (`169.254.169.254`) is always allowed,
and outbound TCP port 25 to the internet is blocked.

The target is the VM the rule protects, **not** the packet's destination. An ingress rule
"source `10.10.0.0/22`, target service account `db-vm@...`" means "DB VMs accept from the GKE
node range", and nothing about the nodes themselves. A connection from A to B needs A's
egress *and* B's ingress to allow it.

**Tags vs service accounts as targets.** Network tags are free text that anyone who can edit
the instance can add, so adding `db` to a VM quietly changes which rules apply to it. A
service account can only be changed by someone allowed to act as it, and only while the VM is
stopped. Use service accounts (or IAM-governed secure tags with firewall policies) for
anything security-relevant.

**GKE and firewall rules.** With VPC-native clusters a pod's traffic leaves with the **pod
IP** as its source, from the node's interface. So the node's tags and service account decide
which rules apply to the pod, but a rule that allows "the node range" does not allow the
pods. That one line is behind a large share of "the pod can't reach the database" tickets.

### Firewall policies: org, folder, network

**Firewall policies** are rule containers you attach somewhere:

- **Hierarchical firewall policies** attach to the organization or a folder. Their rules can
  `allow`, `deny` or `goto_next` (hand the decision to the next level).
- **Global and regional network firewall policies** attach to one network; they support
  features VPC rules don't (secure tags as targets, address groups and, in higher Cloud NGFW
  tiers, FQDN, geolocation and threat-intelligence objects; check the current tiers).

Evaluation order for a packet:

1. The organization's policy rules, by priority. `allow` or `deny` is final; `goto_next`, or
   no match, moves on.
2. Each folder's policy, from the top folder down, the same way.
3. The network: VPC firewall rules and the network firewall policies, in the network's
   configured enforcement order (by default VPC rules first; check
   `networkFirewallPolicyEnforcementOrder` on yours).
4. The implied rules.

Two consequences. An `allow` high in the tree can't be blocked lower down (the org's "always
allow IAP SSH" rule wins over a project's deny). And **hierarchical policies follow the
network's project**, not the VM's: in a Shared VPC, the policies that apply are those on the
**host project's** folders and org. A policy on the `prod` folder protects nothing in a
service project under `prod` if the host project lives under `platform`. Check
what actually applies with:

```bash
gcloud compute networks get-effective-firewalls shop-vpc --project=platform-net
gcloud compute instances network-interfaces get-effective-firewalls db-1 --zone=us-central1-a --project=shop-prod
```

### Shared VPC

**Shared VPC** lets one **host project** own a network that **service projects** use. The
network team owns subnets, routes, firewall rules, Cloud NAT, VPN and Interconnect in the
host; application teams own their VMs, clusters and IAM in their service projects, which are
billed for what they run.

```bash
gcloud compute shared-vpc enable platform-net
gcloud compute shared-vpc associated-projects add shop-prod --host-project=platform-net
gcloud compute networks subnets add-iam-policy-binding prod-gke --region=us-central1 \
    --project=platform-net --member=group:shop-devs@example.com --role=roles/compute.networkUser
```

- **Shared VPC Admin** (`roles/compute.xpnAdmin`, granted at the org or a folder) enables
  hosts and attaches service projects. A service project attaches to one host.
- **Network User** (`roles/compute.networkUser`) on a **subnet** (not the host project) lets a
  principal create resources in that subnet only.
- **GKE in a service project** needs the service project's GKE service agent
  (`service-PROJECT_NUMBER@container-engine-robot.iam.gserviceaccount.com`) to hold
  `roles/container.hostServiceAgentUser` on the host project and Network User on the subnet,
  and the Google APIs service agent (`PROJECT_NUMBER@cloudservices.gserviceaccount.com`)
  Network User too, for node pools. The numbers are the **service** project's.
- Firewall rules live in the host project. GKE wants to create some for itself (health
  checks, control plane); either give its service agent rights in the host or pre-create
  them, which most network teams prefer.
- The org policy `compute.restrictSharedVpcSubnetworks` limits which subnets a folder's
  projects may use, so a dev project can't pick a prod subnet even if granted.

### Private Google Access and Cloud NAT

Private VMs (no external IP) need two separate paths:

- **To Google APIs: Private Google Access (PGA)**, a per-subnet switch. With it on, VMs with
  only internal IPs reach `storage.googleapis.com` and friends over Google's network.
  - Default domains work as is.
  - `private.googleapis.com` (`199.36.153.8/30`) is a small fixed range for most APIs, handy
    when egress is locked down: allow `tcp:443` to that range.
  - `restricted.googleapis.com` (`199.36.153.4/30`) serves only APIs that VPC Service
    Controls supports. Use it inside a perimeter so nothing can reach an unprotected API.
  - Using either VIP needs DNS: a private Cloud DNS zone for `googleapis.com` with A records
    for the four VIP addresses and a `*.googleapis.com` CNAME, and the same for other Google
    domains you use (`pkg.dev` for Artifact Registry, `gcr.io`).
  - The route to the VIP must go to the default internet gateway (traffic still stays on
    Google's network). Replacing the default route without adding one for the VIP breaks PGA.
- **To the internet: Cloud NAT**, a regional, managed NAT configured on a Cloud Router. No
  NAT VM sits in the path; each host does the translation. Busy GKE clusters can run out of
  NAT source ports; watch the NAT metrics and logs and size ports per VM (06 l07).

```bash
gcloud compute networks subnets update prod-gke --region=us-central1 --project=platform-net \
    --enable-private-ip-google-access
gcloud compute routers nats create nat-usc1 --router=router-usc1 --region=us-central1 \
    --project=platform-net --auto-allocate-nat-external-ips --nat-all-subnet-ip-ranges
```

### VPC Service Controls

IAM decides *who* may call an API. **VPC Service Controls (VPC-SC)** decide *from where and
to where* data may move through Google APIs. It exists for one threat: valid credentials used
to copy data somewhere it shouldn't go (a stolen key, a malicious insider, a misconfigured
pipeline).

- A **service perimeter** contains projects and lists **restricted services**
  (`storage.googleapis.com`, `bigquery.googleapis.com`, ...). Calls to those services on
  resources inside the perimeter are checked; other services aren't.
- Calls **within** the perimeter (a VM in a perimeter project calling an API on a resource in
  the same perimeter) are allowed, subject to IAM.
- **Ingress**: a call from outside (the internet, or a network or project outside the
  perimeter) to a resource inside is denied unless it matches an **access level** (source IP
  ranges, device policy, identities; defined in Access Context Manager) or an **ingress rule**
  (these identities, from these sources, to these services and resources).
- **Egress**: a call that involves a resource outside the perimeter, made from inside or
  touching data inside, is denied unless an **egress rule** allows it. Copying an object from
  a perimeter bucket to a bucket in a personal project is the textbook case. Access levels
  never allow egress.
- **Perimeter bridges** connect two perimeters; ingress and egress rules have largely
  replaced them because they are narrower.
- **Dry-run perimeters** log what *would* be denied without denying it. Every rollout starts
  there.

An illustrative ingress and egress rule (check the reference for the full schema):

```yaml
ingressPolicies:
- ingressFrom:
    identities:
    - serviceAccount:ci-builder@platform-ci.iam.gserviceaccount.com
    sources:
    - accessLevel: "*"
  ingressTo:
    operations:
    - serviceName: storage.googleapis.com
      methodSelectors:
      - method: "*"
    resources:
    - projects/300000000041
egressPolicies:
- egressFrom:
    identityType: ANY_IDENTITY
  egressTo:
    operations:
    - serviceName: bigquery.googleapis.com
      methodSelectors:
      - method: "*"
    resources:
    - projects/300000000099
```

Resources are **project numbers**, not IDs, one of the more common reasons a rule "doesn't
work".

**"Why is my API call denied?"** A VPC-SC denial looks like an IAM error until you read it:

```text
Request is prohibited by organization's policy. vpcServiceControlsUniqueIdentifier: 2Jm7Kx...
```

The unique identifier is the key. Search the audit logs for it (l06): the **Policy Denied**
audit log entry carries `protoPayload.metadata.violationReason` (values such as
`NO_MATCHING_ACCESS_LEVEL` or `RESOURCES_NOT_IN_SAME_SERVICE_PERIMETER`), the perimeter name,
and whether the violation was ingress or egress, with the source and target it evaluated. The
console's VPC-SC troubleshooter takes the same identifier. Then decide: is the flow
legitimate (write a narrow ingress or egress rule) or is the perimeter doing its job?

Things VPC-SC breaks that nobody expects: Cloud Build or CI outside the perimeter pushing into
it, log sinks writing to a project outside it, Terraform run from a laptop, the console used
from home, BigQuery queries joining a dataset across the boundary. Dry run finds these first.

## Try it

The challenge's network is in `challenge/net/`. Before you start it, work these two by hand,
writing down each step of the evaluation order:

```bash
cd challenge
python3 -m json.tool net/firewall.json | less      # the rules, policies and instances
```

1. A pod at `10.20.3.7` on `gke-shop-node-a` connects to `db-1` on `tcp:5432`. Walk egress on
   the node (org policy, platform folder policy, VPC rules), then ingress on `db-1`. Which
   rule decides each side? Why does the node itself (`10.10.0.5`) get a different answer?
2. Which hierarchical policies apply to `db-1`? It's in `shop-prod`, under the `prod` folder.
   Look at where `shop-vpc` lives before you answer.

Then a quick CIDR warm-up with Python, the same checks the challenge's IP plan gets:

```bash
python3 -c 'import ipaddress as i; print(i.ip_network("10.67.0.0/15", strict=False))'
python3 -c 'import ipaddress as i; print(i.ip_network("10.66.0.0/15").overlaps(i.ip_network("10.66.0.0/16")))'
python3 -c 'import ipaddress as i; print(i.ip_network("10.65.0.0/18").num_addresses, i.ip_network("10.64.17.128/26").subnet_of(i.ip_network("10.64.0.0/13")))'
```

The first prints `10.66.0.0/15`. Explain why a `/15` "starting at 10.67" can't avoid a vendor
network on `10.66.0.0/16`, before you plan anything near it.

## Common mistakes

- **Allowing the node range and expecting pods to match.** Pod traffic carries pod IPs.
- **Network tags as a security boundary.** Anyone who can edit the VM can add one.
- **A hierarchical policy on the service project's folder** in a Shared VPC: it doesn't apply;
  the host project's ancestry does.
- **Forgetting deny wins ties**, or that a lower *number* is a higher priority.
- **Granting `compute.networkUser` on the host project** instead of the subnet: every subnet,
  prod included, becomes usable.
- **Missing GKE service-agent grants** in Shared VPC: cluster creation fails with a
  permissions error naming the host project.
- **A deny-all egress rule without an allow for the API VIP**, or a replaced default route:
  Private Google Access silently stops working.
- **`restricted.googleapis.com` without the DNS zone**, so clients still resolve the public
  addresses.
- **Enforcing a perimeter without dry run.** CI, log sinks and dashboards outside it break at
  once.
- **Project IDs in VPC-SC rules.** Perimeters and rules take project numbers.

## AWS ↔ GCP

| Concern | Google Cloud | AWS |
|---|---|---|
| Network scope | VPC is global, subnets regional | VPC is regional, subnets per AZ |
| Multi-region private network | one VPC | one VPC per region + peering or Transit Gateway / Cloud WAN |
| Stateful filtering | firewall rules and policies, per VM interface | security groups (per ENI, allow only) |
| Stateless filtering | none needed; deny rules exist in firewall rules | network ACLs per subnet |
| Org-wide rules | hierarchical firewall policies | Firewall Manager policies |
| Shared network | Shared VPC (host + service projects) | VPC sharing with AWS RAM (owner + participant accounts) |
| Private access to provider APIs | Private Google Access, `private`/`restricted` VIPs, PSC | VPC endpoints (gateway for S3/DynamoDB, interface for the rest) |
| Outbound NAT | Cloud NAT (managed, no appliance in path) | NAT gateway per AZ |
| Data exfiltration perimeter | VPC Service Controls | VPC endpoint policies + SCP/RCP conditions (`aws:SourceVpce`, `aws:ResourceOrgID`), data perimeter patterns |
| "What applies to this VM?" | `get-effective-firewalls`, Connectivity Tests | Reachability Analyzer, effective SG view |

## Check yourself

1. An ingress rule at priority 1000 allows `tcp:5432` from `10.10.0.0/22` to target SA
   `db-vm`. A deny at priority 1000 denies `tcp:5432` from `0.0.0.0/0` to the same target.
   What happens to a connection from `10.10.0.5`?
2. Why is a target service account a stronger control than a target tag?
3. Your `prod` folder has a hierarchical policy denying traffic from the dev range. A dev VM
   still reaches a prod VM in the Shared VPC. Give the most likely reason.
4. A private GKE node can pull images from Artifact Registry but can't reach a SaaS API on the
   internet. What's missing, and why does the registry work?
5. A Cloud Build job in project `platform-ci` writes to a bucket in a perimeter and gets
   "Request is prohibited by organization's policy". IAM is fine. What do you look up, and what
   are the two narrow fixes?
6. Why can an access level let a user read from a perimeter bucket from the office, but not
   copy that object to a bucket in their own project?

<details>
<summary>Answers</summary>

1. Denied: both rules match at the same priority, and deny beats allow. Give the allow a lower
   number (higher priority) than the catch-all deny.
2. A tag can be added by anyone who can edit the instance; a VM's service account can only be
   set by someone allowed to act as it, and only while the VM is stopped.
3. Hierarchical policies apply according to the network's project. The host project is not
   under `prod`, so the `prod` folder's policy never applies to that network. Attach the
   policy where the host project's ancestry will see it (or use network firewall policies in
   the host).
4. Cloud NAT (or a proxy) for internet egress. Artifact Registry is a Google API, reached
   through Private Google Access, which needs no NAT.
5. The VPC-SC unique ID in the error, in the Policy Denied audit logs: perimeter, direction
   (ingress) and violation reason. Fixes: an ingress rule for the build's service account to
   that service and project, or run the build inside the perimeter (a private pool in a
   perimeter project).
6. Access levels allow ingress only. The copy involves a resource outside the perimeter, which
   is egress, and only an egress rule can allow it.

</details>

## The challenge

[challenge/](challenge/): three artifacts from a network review. Decide 16 connections in a
Shared VPC with org and folder firewall policies, tags, service accounts, pods and
always-allowed traffic, naming the deciding rule; plan non-overlapping primary, pod, service
and control-plane ranges for three GKE clusters inside an allocation full of things you can't
touch; and decide 12 Google API calls against two VPC-SC perimeters with access levels,
ingress and egress rules.

## Optional: on a real project ☁

Not graded. Needs a project with billing. Cost: two `e2-micro` VMs for an hour, a few cents;
Connectivity Tests have a per-test charge (check current pricing).

1. Create a custom-mode VPC with one subnet, two VMs without external IPs (one with a tag
   `db`), and a rule allowing `tcp:5432` to the tag from the subnet range.
2. Run a Connectivity Test from one VM to the other on 5432 and on 22, and read which rule
   each trace names. Then `get-effective-firewalls` on the network.
3. Turn on Private Google Access and confirm `gcloud storage ls` works from a VM over IAP SSH
   (`gcloud compute ssh --tunnel-through-iap`; allow `35.235.240.0/20` on 22 first).
4. Teardown: delete the VMs, the firewall rules, the connectivity tests, the subnet and the
   network, in that order.

## Further reading

- *Official Google Cloud Certified Professional Cloud Security Engineer Exam Guide*, 2nd ed.
  (Chowdhary, Kulkarni): ch 7 (VPC scope, firewall rule anatomy, Shared VPC, peering, routes),
  ch 8 (Private Google Access and the API VIPs, Cloud NAT, IAP; the book's VPC-SC material is
  in the same part).
- *Google Cloud Certified Professional Cloud Network Engineer Guide* (Ipsale, Gilioli): ch 3
  (implementing VPCs, Shared VPC and peering), ch 6 (firewall rules and policies, network
  security).
- *Google Cloud Cookbook* (Costa, Hodun): ch 12 (VPC basics, firewall rules, VPC Service
  Controls in practice).
- VPC overview: <https://cloud.google.com/vpc/docs/vpc>
- Firewall policies and evaluation order: <https://cloud.google.com/firewall/docs/firewall-policies-overview>
- Shared VPC: <https://cloud.google.com/vpc/docs/shared-vpc>, GKE in Shared VPC:
  <https://cloud.google.com/kubernetes-engine/docs/how-to/cluster-shared-vpc>
- Private Google Access: <https://cloud.google.com/vpc/docs/configure-private-google-access>
- VPC Service Controls overview: <https://cloud.google.com/vpc-service-controls/docs/overview>,
  ingress and egress rules: <https://cloud.google.com/vpc-service-controls/docs/ingress-egress-rules>,
  troubleshooting: <https://cloud.google.com/vpc-service-controls/docs/troubleshooting>
