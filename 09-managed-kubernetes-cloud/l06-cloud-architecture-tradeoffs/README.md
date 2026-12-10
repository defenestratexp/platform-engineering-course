# l06 Cloud architecture trade-offs: frameworks, landing zones, topology, data and DR

By the end you can run a workload through the AWS and Google Cloud well-architected
frameworks, describe a multi-account or multi-project landing zone and the guardrails at its
top, choose a network topology for a set of VPCs, pick storage and a managed database by
access pattern, choose a DR strategy from RTO, RPO, residency and cost, put a number on each
option, and write the decision down as an ADR that someone else can check.

## Why it matters on a platform team

Clusters sit inside accounts, projects, networks and databases that someone designed. The
platform team is usually that someone, or at least the team that has to live with the
design: which account a new service goes in, whether its VPC can reach the shared services,
what happens to its data when a region goes away, and what all of that costs. These decisions
are expensive to reverse, so they're argued in reviews and written down as **architecture
decision records (ADRs)**. Being able to put numbers on the options is what moves the
argument from opinion to arithmetic.

l04 covered multi-region **clusters**: failover capacity, data residency for failover targets,
fleet-level quota and cost levers. This lesson is the layer underneath: the cloud estate those
clusters live in. [f09](../../00-fundamentals/f09-cloud-identity/) covered SCP and
organization-policy evaluation, and [06 l07](../../06-kubernetes-networking/l07-cloud-networking/)
covered peering, Shared VPC and Private Service Connect basics; both are assumed.

## Concepts

### Well-architected frameworks

Both clouds publish their accumulated design advice as a framework of **pillars**, each a set of
design principles and review questions:

| AWS Well-Architected Framework | Google Cloud Well-Architected Framework |
|---|---|
| Operational excellence | Operational excellence |
| Security | Security, privacy and compliance |
| Reliability | Reliability |
| Performance efficiency | Performance optimization |
| Cost optimization | Cost optimization |
| Sustainability | Sustainability |

(As of 2026-12; Google renamed its "Architecture Framework" to "Well-Architected Framework" and
has reorganised it more than once, so check the current page.) Both also publish **lenses** or
**perspectives** for particular workload types: serverless, SaaS, analytics, AI and ML,
financial services.

How they're used, which is what matters:

- A **review** walks one workload through each pillar's questions and records honest answers.
  On AWS the Well-Architected Tool turns unmet practices into **high-risk issues** and keeps
  **milestones** so you can show progress. The output is a prioritised improvement list, and
  the review is repeated as the workload changes. A review that produces no tickets was
  theatre.
- **The pillars conflict.** Multi-region reliability costs money and energy; aggressive cost
  cutting (single AZ, no spare capacity) erodes reliability. The frameworks don't resolve
  that for you; they make sure the trade-off is made on purpose and written down.
- A few ideas worth carrying from the reliability pillar: **availability** (the fraction of
  time something is up) and **reliability** (how consistently it does its job when needed) are
  different targets; steady-state availability is roughly `MTBF / (MTBF + MTTR)`, so recovering
  faster is often a cheaper lever than failing less; a backup or standby that has never been
  failed over to is not recovery.

### Landing zones: accounts, projects and guardrails

A **landing zone** is the pre-built structure every workload lands in: the account or project
hierarchy, identity, central logging, the network, and the guardrails. Built once, as code, so
that a new team gets a compliant account in minutes instead of a ticket queue.

**AWS: many accounts, organised in an AWS Organization.**

- The account is the strongest isolation boundary AWS offers: separate IAM, quotas, billing
  and blast radius. So estates use **many** accounts: per environment, per team or product, and
  for shared functions.
- **Organizational units (OUs)** group accounts into a tree (`Security`, `Infrastructure`,
  `Workloads/Prod`, `Workloads/NonProd`, `Sandbox`, `Suspended`), and policies attach to OUs.
- **Service control policies (SCPs)** cap what any principal in an account can do;
  **resource control policies (RCPs)** cap what can be done **to** resources in it. Neither
  grants anything (f09 has the evaluation rules). Typical guardrails: deny regions outside
  the approved list (a `Deny` with a condition on `aws:RequestedRegion`), deny leaving the
  organization, deny disabling CloudTrail or GuardDuty, deny creating IAM users with access
  keys.
- **AWS Control Tower** builds and governs a landing zone: a management account, a **log
  archive** account (every account's CloudTrail and Config logs, write-once for most people)
  and an **audit** account (security tooling with read access everywhere), an **Account
  Factory** that vends new accounts into OUs, and **controls**: preventive (SCPs), detective
  (Config rules) and proactive (checks before resources are created).
- Shared things are shared, not copied: **AWS RAM** shares subnets (a central network account
  owns the VPC; workload accounts launch into its subnets) and Transit Gateways across
  accounts. **IAM Identity Center** gives people short-lived role sessions in each account from
  one corporate identity.

**Google Cloud: one organization, folders, projects.**

- Resources live in **projects**; projects sit in **folders** (by environment, business unit
  or team) under the **organization**. IAM allow policies are **inherited** down that tree,
  so a grant on a folder applies to every project in it.
- **Organization policies** set constraints on configuration down the tree:
  `constraints/gcp.resourceLocations` for data residency, `iam.disableServiceAccountKeyCreation`,
  `compute.vmExternalIpAccess`, `compute.requireOsLogin` and many more. **IAM deny policies**
  cap permissions; **VPC Service Controls** put a perimeter around APIs so data can't be copied
  out even with valid credentials.
- **Shared VPC**: a host project owns the network; service projects use its subnets. That's the
  landing zone's network spine. Google's **enterprise foundations blueprint** (Terraform)
  is the reference landing zone.

| | AWS | Google Cloud |
|---|---|---|
| Isolation unit | account | project |
| Grouping | OU | folder |
| Permission ceiling | SCP (principals), RCP (resources) | IAM deny policies |
| Configuration guardrails | SCP conditions, Config rules, Control Tower controls | organization policy constraints |
| Data exfiltration perimeter | SCP/RCP conditions, VPC endpoint policies | VPC Service Controls |
| Central network | network account + RAM-shared subnets, Transit Gateway | Shared VPC host project, NCC |
| Landing-zone tooling | Control Tower, Account Factory (for Terraform) | enterprise foundations blueprint, Fabric FAST |

Kubernetes fits into this as: one cluster per account or project per environment (sometimes
per team), cluster networks from the central IP plan, workload identity roles created in the
workload's own account or project, and the organization guardrails applying to everything the
cluster's controllers create.

### Network topologies

Once there are more than a handful of VPCs, how they connect is a design decision of its own.

**Peering.** A direct link between two VPCs. Simple, no hourly charge, full bandwidth. But it
is **non-transitive** on both clouds: A↔B and B↔C does not give A↔C, so connecting `n` VPCs to
each other takes `n(n − 1)/2` links (5 VPCs: 10; 20 VPCs: 190), each with its own routes. It
can't route overlapping CIDRs, and there are per-VPC peering limits. Good for a few VPCs that
talk a lot.

**Hub and spoke.** Every VPC attaches once to a hub, and the hub's route tables decide who
reaches whom.

- **AWS Transit Gateway** is a regional router: VPCs, VPNs and Direct Connect attach to it;
  several **TGW route tables** separate domains (prod can't reach dev, everything reaches
  shared services and the inspection VPC); TGWs in different regions **peer**. You pay per
  attachment-hour and per GB processed, so a chatty pair of VPCs costs more through a TGW than
  peered directly; many estates use both (hub for most, peering for the heavy pairs).
  **AWS Cloud WAN** manages a global network of segments on top of the same idea, from one
  policy.
- **Google Cloud**: a VPC is already **global** (subnets are regional, routing spans regions),
  so many estates need fewer VPCs to begin with. **Shared VPC** puts many projects on one
  network. **Network Connectivity Center (NCC)** is the hub: VPC spokes give connectivity
  between VPCs through the hub (useful where peering's limits or non-transitivity hurt), and
  hybrid spokes bring in VPN, Interconnect and SD-WAN.
- An **inspection** pattern routes traffic between spokes, or to the internet, through
  firewall appliances or a managed firewall in a dedicated VPC; the hub's route tables send it
  there.

**Service endpoints.** When one VPC only needs to **consume a service** in another (and
nothing else), don't join the networks at all: **AWS PrivateLink** (an interface endpoint
fronting a provider's NLB) or **GCP Private Service Connect** puts an address for the service in
the consumer's own subnet. It works with **overlapping CIDRs**, exposes one service rather than
a whole network, and is billed per endpoint-hour and per GB.

Choosing, in order: does anything need transitive routing (to on-premises, to shared services
through a hub)? Do the CIDRs overlap? Is it one-way service consumption? How many VPCs, and how
much traffic? Then price the options that remain.

### Data and storage: choose by access pattern

**Storage shapes.**

| Shape | AWS | Google Cloud | Use for | Watch out |
|---|---|---|---|---|
| Block | EBS (zonal); instance store (ephemeral) | Persistent Disk / Hyperdisk (zonal; regional PD replicates to two zones) | one writer, low latency: databases, a pod's volume | a zonal disk pins its pod to that zone; snapshots to move it |
| File | EFS (regional or one zone), FSx | Filestore, NetApp Volumes | many readers and writers sharing POSIX files | per-GB and throughput pricing; latency higher than block |
| Object | S3 (regional; storage classes by access frequency) | Cloud Storage (regional, dual-region, multi-region; classes) | anything large, shared, or served over HTTP; backups | per-request and retrieval fees; minimum storage durations on colder classes |

Storage classes trade price for retrieval speed and fees; lifecycle rules move objects down
as they age. Versioning protects against overwrites but keeps every version billing until a
lifecycle rule expires it.

**Managed databases.** Start from how the data is read and written: by key or by query,
transactions across records or not, read-heavy or write-heavy, one region or several.

| Need | AWS | Google Cloud |
|---|---|---|
| Relational, one region, HA | RDS Multi-AZ (synchronous standby, automatic failover) | Cloud SQL HA (regional) |
| Relational, read scale | read replicas (asynchronous: replica lag, read-your-writes breaks) | read replicas |
| Relational, cross-region DR | cross-region replicas; Aurora Global Database (storage-level replication, typically about a second behind, as of 2026-12) | Cloud SQL cross-region replicas; AlloyDB cross-region replication |
| Relational, multi-region writes with strong consistency | Aurora DSQL (check region availability, as of 2026-12) | Spanner multi-region |
| Key-value / document at any scale | DynamoDB (global tables replicate asynchronously, last writer wins) | Firestore, Bigtable |
| Cache | ElastiCache, MemoryDB | Memorystore |

The DR consequence: **the database's replication sets the RPO**. Synchronous replication
(within a region, or Spanner-style multi-region) gives an RPO of zero and costs write
latency; asynchronous replication gives an RPO of "the lag at the moment of failure"; backups
give an RPO of the backup interval.

### Disaster recovery: four strategies

Two numbers drive DR, and both are set by the business, not by engineers:

- **RTO** (recovery time objective): the longest the service may be down after a disaster.
- **RPO** (recovery point objective): the most data, measured in time, that may be lost.

What actually happened in an incident or a test is the **RTA** and **RPA** (recovery time and
point *actual*). Until you've measured those in a drill, the objectives are hopes.

The four strategies, from cheapest and slowest to most expensive and fastest:

| Strategy | What runs in the DR region before the disaster | Typical RTO | Typical RPO | Cost driver |
|---|---|---|---|---|
| **Backup and restore** | nothing but backups (snapshots, object copies) | hours | the backup interval | storage and copy transfer |
| **Pilot light** | the data layer (database replicas), kept in sync; no app tier | tens of minutes | minutes or less (replication lag) | replica compute and storage |
| **Warm standby** | a scaled-down but working copy of everything | minutes | seconds to minutes | replica plus a fraction of app capacity |
| **Active-active** (multi-site) | full capacity, serving traffic in both regions | near zero | near zero (with synchronous or conflict-free data) | double capacity, multi-region data |

What really sets each number:

- **Backup and restore RTO** grows with the data: provision everything, then restore
  terabytes at a finite rate. A strategy that looks fine for 50 GB misses the RTO at 8 TB.
- **Pilot light and warm standby RTO** is how fast you can create or scale the app tier, plus
  failover of the data, plus DNS or load-balancer switching. Capacity in the DR region during a
  regional outage is not guaranteed; everyone else is failing over too (l04).
- **Active-active** needs the application designed for it: writes in both regions means
  either a multi-region database with synchronous commit (and its latency) or conflict
  handling. Most "active-active" designs are active-active for reads and single-writer for
  writes.
- **Replication is not backup.** A delete, a bad migration or ransomware replicates to the DR
  region within seconds. Every strategy above still needs point-in-time backups with retention
  and, for the critical data, immutability (S3 Object Lock, Cloud Storage bucket locks).

The method, per workload: list the strategies × the regions residency allows; compute each
one's RTO, RPO and monthly cost; drop those that miss the RTO or RPO; take the cheapest that
remains. If that's over budget, the answer is a conversation (more budget, or a looser
objective signed off by the business), not a strategy that quietly misses the requirement.
That is exactly the challenge.

### Migration strategies: the 7 Rs

When workloads move to (or within) the cloud, each gets one of the **7 Rs**:

| R | Means | When |
|---|---|---|
| **Retire** | switch it off | nobody uses it; often 10%+ of a portfolio |
| **Retain** | leave it where it is, for now | end of life soon, hard dependencies, compliance |
| **Rehost** | lift and shift to VMs unchanged | speed; the first step, carrying every existing flaw |
| **Relocate** | move a hypervisor estate as-is (VMware to a cloud VMware service) | data-centre exit on a deadline |
| **Repurchase** | replace with SaaS | commodity functions (email, CRM, ticketing) |
| **Replatform** | change the platform, not the code (managed database, containers) | cheap wins: patching and backups go away |
| **Refactor** | re-architect for the cloud | biggest payoff and cost; where the business needs speed or scale |

(The older list had six; Relocate was added later. Google's migration guides use their own
terms, such as "lift and shift", "improve and move" and "rip and replace", for the same
ideas.) Two warnings carry across both clouds: rehosting is a first step, so budget the
modernisation that follows or it never happens (15 l04 calls the stuck version an
anti-pattern); and the business case is total cost of ownership, including staff and on-call
time, not the instance bill.

### Writing it down: the ADR

An ADR is a short, dated record of one decision. The format that has stuck:

- **Title and ID**, **status** (proposed, accepted, superseded by ADR-NNN).
- **Context**: the forces at play: requirements, constraints, numbers.
- **Decision**: what was chosen, stated so that someone could check it.
- **Consequences**: what it costs, what becomes easier and harder, what has to happen next
  (drills, sign-offs, follow-up work).
- **Alternatives considered**, each with why it lost.

ADRs live next to the code (a `docs/adr/` directory) and are never edited after acceptance,
only superseded. Their value is the next engineer finding out **why**, two years later.

## Try it

Price one option by hand from the challenge inputs, then check it with `jq`:

```bash
cd challenge/inputs
# checkout's app tier at peak, in vCPU
jq '.workloads[] | select(.name=="checkout") | (.peak_rps / .rps_per_vcpu | ceil)' requirements.json
# vCPU-hour price per region, cheapest first
jq -r '.vcpu_hour | to_entries | sort_by(.value)[] | "\(.key)\t\(.value)"' price-sheet.json
# which regions may hold EU-only data
jq -r '.regions | to_entries[] | select(.value.jurisdiction=="EU") | .key' regions.json
```

Then, on paper: the monthly cost of a **pilot light** for `eu-profile` in `eu-north` (compute
for its database vCPU only, replica storage, transfer), and whether backup and restore could
meet its RPO at all.

If you have an AWS account, look at a real Well-Architected review structure:
`aws wellarchitected list-lenses` and `aws wellarchitected get-lens --lens-alias wellarchitected
--query 'Lens.Name'` (read-only). On Google Cloud, `gcloud resource-manager org-policies
list --project=PROJECT_ID` shows the constraints that apply to a project.

## Common mistakes

- **Choosing DR by habit** ("everything tier 1 is active-active"). Most workloads' RTO and RPO
  are met by pilot light or warm standby at a fraction of the cost.
- **Backup and restore for large data with a tight RTO.** The restore rate, not the backup,
  sets the RTO.
- **DR region chosen by price, ignoring residency.** The cheapest region may be in the wrong
  jurisdiction; the residency rule applies to backups and replicas too.
- **Counting replication as backup.** Deletes and corruption replicate.
- **Never failing over.** Objectives without drills; the first real failover finds the hard-coded
  region, the missing quota, the expired certificate.
- **A full mesh of peering** that grew one link at a time until nobody can say who reaches
  whom; or a Transit Gateway in front of two VPCs exchanging terabytes, paying per GB for
  nothing.
- **Overlapping CIDRs** discovered at connection time. Allocate from one IP plan (IPAM) from
  day one; PrivateLink / PSC is the escape hatch, not the plan.
- **One giant account or project** for everything: no blast-radius control, quotas shared by
  all, and an IAM policy nobody can read.
- **Guardrails nobody can see**, so teams hit an SCP or an org policy as a mysterious
  `AccessDenied`. Publish them, and test them in a sandbox OU or folder.
- **ADRs edited after the fact**, so the record says what we do, not what we decided and why.

## AWS ↔ GCP

| | AWS | Google Cloud |
|---|---|---|
| Framework | AWS Well-Architected (6 pillars), WA Tool, lenses | Google Cloud Well-Architected Framework (pillars, perspectives) |
| Landing zone | Organizations, OUs, Control Tower, Account Factory | organization, folders, projects, enterprise foundations blueprint |
| Guardrails | SCPs, RCPs, Config rules | organization policies, IAM deny, VPC Service Controls |
| Hub-and-spoke | Transit Gateway (regional, peered), Cloud WAN | Shared VPC, Network Connectivity Center |
| Private service access | PrivateLink | Private Service Connect |
| Multi-region SQL | Aurora Global Database, Aurora DSQL | Spanner, AlloyDB / Cloud SQL cross-region replicas |
| Multi-region key-value | DynamoDB global tables | Firestore multi-region, Bigtable replication |
| Object storage geography | regional buckets + replication | regional, dual-region, multi-region buckets |
| DR guidance | "Disaster recovery of workloads on AWS" whitepaper | "Disaster recovery planning guide" |
| Migration | 7 Rs, Migration Hub, Application Migration Service | Migration Center, Migrate to Virtual Machines |

## Check yourself

1. A workload needs RTO 30 minutes and RPO 5 minutes. Which strategies can't meet it, and which
   is likely cheapest among those that can?
2. Why can backup and restore miss an RTO of 3 hours for one workload and meet it easily for
   another with the same infrastructure?
3. Six VPCs must all reach each other and an on-premises network. Why not peering, and what do
   you use on each cloud?
4. Two VPCs have overlapping `10.0.0.0/16` ranges and one only calls an API in the other. What
   connects them?
5. What is the difference between an SCP and an IAM policy, and where would you put "no
   resources outside the EU"? Where on Google Cloud?
6. Your DR region holds an async replica that's 2 seconds behind and an hourly backup. Someone
   runs `DELETE FROM orders` by mistake. What is your RPO for that event, and why?

<details>
<summary>Answers</summary>

1. Backup and restore (RPO is the backup interval, and RTO is restore time; both too long here).
   Pilot light and warm standby can meet it if their recovery is fast enough; pilot light is
   cheaper because no app tier runs, provided the app tier can be built within the RTO
   (otherwise warm standby).
2. Its RTO includes restoring the data at a finite rate: small data restores in minutes,
   terabytes take hours. Provisioning time is the same for both.
3. Peering is non-transitive (15 links for a mesh of six, and no path through to on-premises).
   A hub: Transit Gateway with VPC and VPN/Direct Connect attachments on AWS; Shared VPC or
   Network Connectivity Center with hybrid spokes on Google Cloud.
4. A service endpoint: PrivateLink (endpoint service on an NLB, interface endpoint in the
   consumer) or Private Service Connect. Neither joins the networks, so the overlap doesn't
   matter.
5. An IAM policy grants permissions to a principal; an SCP caps what any principal in the
   account may do and grants nothing. "EU only" is an SCP denying requests whose
   `aws:RequestedRegion` isn't an EU region (with exceptions for global services). On Google
   Cloud, the organization policy `gcp.resourceLocations` on the org or folder.
6. Up to an hour (back to the last backup before the delete), not 2 seconds: the replica
   applied the delete too. Replication protects against losing a region, not against
   bad writes; point-in-time recovery would narrow it.

</details>

## The challenge

[challenge/README.md](challenge/README.md): offline. Five workloads with RTO, RPO, residency,
budget, traffic and network needs, and a price sheet. Choose the cheapest DR strategy, DR region
and network topology that meet each one's requirements, with costs to the cent, in an ADR per
workload; `verify.sh` recomputes everything from the inputs.

## Further reading

- *AWS for Solutions Architects*, 2nd ed.: ch 2 (the Well-Architected Framework), ch 3
  (migration and the 7 Rs, redundancy patterns, RTO and RPO), ch 4 (networking: peering, Transit
  Gateway, PrivateLink, hybrid), ch 5 (storage), ch 7 (choosing a database), ch 8 (security,
  Organizations, SCPs and Control Tower).
- *Mastering Elastic Kubernetes Service on AWS*, 2nd ed. (Orr): ch 2 (EKS cost model and
  network costs), ch 13 (Application Recovery Controller integration).
- AWS Well-Architected Framework: <https://docs.aws.amazon.com/wellarchitected/latest/framework/welcome.html>
- Google Cloud Well-Architected Framework (version-sensitive, as of 2026-12):
  <https://cloud.google.com/architecture/framework>
- Disaster recovery of workloads on AWS:
  <https://docs.aws.amazon.com/whitepapers/latest/disaster-recovery-workloads-on-aws/disaster-recovery-options-in-the-cloud.html>
- Google Cloud disaster recovery planning guide:
  <https://cloud.google.com/architecture/dr-scenarios-planning-guide>
- AWS multi-account strategy (organizing your environment):
  <https://docs.aws.amazon.com/whitepapers/latest/organizing-your-aws-environment/organizing-your-aws-environment.html>
- AWS Control Tower: <https://docs.aws.amazon.com/controltower/latest/userguide/what-is-control-tower.html>
- Google Cloud enterprise foundations blueprint:
  <https://cloud.google.com/architecture/security-foundations>
- Organization policy constraints: <https://cloud.google.com/resource-manager/docs/organization-policy/org-policy-constraints>
- Transit Gateway: <https://docs.aws.amazon.com/vpc/latest/tgw/what-is-transit-gateway.html>
- Network Connectivity Center: <https://cloud.google.com/network-connectivity/docs/network-connectivity-center/concepts/overview>
- AWS migration strategies (the 7 Rs):
  <https://docs.aws.amazon.com/prescriptive-guidance/latest/large-migration-guide/migration-strategies.html>
- Architecture decision records: <https://adr.github.io/>
