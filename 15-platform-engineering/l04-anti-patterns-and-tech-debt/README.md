# l04 Anti-patterns, technical debt and cost: reviewing a platform like an architect

By the end you can recognise the common cloud-native and platform anti-patterns from the
evidence they leave in design docs, manifests, Terraform and metrics; run an architecture
review that cites that evidence; decide which technical debt to pay, schedule or
deliberately accept; compute waste from requests and usage; and propose migrations
(strangler fig, expand and contract) that don't need a big-bang rewrite.

## Why it matters on a platform team

A Staff engineer joining a platform team inherits years of decisions, some good, some
made under pressure, some never made at all. The first useful thing you can do is a
review: what is here, what hurts, what it costs, and what to fix first. Reviews that list
opinions ("we should use a service mesh") change nothing. Reviews that point at line 31 of
a manifest, put a dollar figure on idle capacity and rank the fixes by risk get funded.

## Concepts

### Anti-patterns leave evidence

An **anti-pattern** is a common response to a problem that looks reasonable and makes
things worse. The useful skill is not knowing their names but recognising their traces.
The ones below come up again and again on cloud-native platforms; *Cloud Native
Anti-Patterns* covers most of them in depth.

**Distributed monolith.** The system was split into services, but they still have to
change and deploy together. Traces: a "release train" with a fixed deploy order, one
Argo CD application or Helm chart for several services, sync waves that encode
dependencies between teams, long synchronous call chains (four services at 99.5% each
give 98% end to end). You pay the costs of distribution (network, partial failure,
observability) without its benefit (independent change). Fix by cutting the coupling that
forces lockstep, usually the shared schema and synchronous calls, one dependency at a
time.

**Shared database.** Several services read and write the same tables. The schema becomes
an unversioned API between teams; any migration is a coordinated release; one team's
heavy query slows everyone. Traces: the same database host and name in several services'
config, cross-service writes ("billing sets `orders.invoice_id`"), all migrations in one
repository. The usual way out is to give each service its own schema and credentials, move
cross-service writes behind an API or events, and migrate with **expand and contract**:
add the new structure, write to both, move readers, then remove the old one, each step
deployable on its own.

**Lift and shift that never moves on.** Moving workloads unchanged (rehosting) is a
legitimate first step; staying there is the anti-pattern. Traces: self-managed databases
on VMs where a managed service exists, sticky sessions, state on local disks, manual
scaling, hand-run provisioning. The bill is often higher than the data centre was, and
none of the cloud's resilience is used. The **7 Rs** (retire, retain, rehost, relocate,
repurchase, replatform, refactor) are the vocabulary for deciding, per workload, where it
should end up.

**Observability as an afterthought.** Logs from every service at DEBUG, shipped
unfiltered at great cost; no traces or correlation IDs, so one request can't be followed
across services; alerts on CPU instead of user-facing symptoms; no SLOs. The tell-tale
metric: **incidents first reported by customers**. Fix by making telemetry a platform
default (the shared client library propagates trace context, the template includes SLO
alerts) rather than a per-team choice (module [12](../../12-observability/)).

**Ticket-ops platform.** The "platform" is a team with a queue. New namespaces, databases,
DNS names and certificates arrive by ticket and are made by hand from a runbook, with a
service-level target in days. It feels safe and controlled; it caps every team's speed at
the platform team's capacity and turns platform engineers into operators. Traces: a
runbook that begins "create the namespace", ticket volumes in the hundreds per quarter,
"copy the RoleBindings from a similar team". Fix by turning the most expensive runbooks
into APIs (l01's roadmap exercise, l02's platform API).

**Over-abstracted platform.** The opposite failure: an API that hides everything, a custom
language nobody else uses, no way to do anything the platform team didn't anticipate.
Every unusual need becomes a feature request and teams fork or bypass the platform.
Healthy platforms have an **escape hatch**: teams can use the layer below, as long as the
same policies apply.

**Build it and they will come.** Capabilities built because the platform team found them
interesting, with no user research and no adoption measures. Traces: features with no
usage data, a portal with three active users, no survey. Fix with l01 and l03.

**Security as an afterthought.** Long-lived service account keys in CI, passwords as
plain environment variables in manifests, secrets in Git, "we'll move to Secret Manager
after launch", a yearly pen test as the main control. Under FedRAMP these are findings
waiting to happen (IA-5 authenticator management, SC-28 protection at rest). Fix with
workload identity federation instead of keys, a secret store with rotation, and controls
in the delivery path (module [11](../../11-devsecops/)).

**Cost blindness.** Nobody can say what a team's workloads cost. Traces: namespaces and
cloud resources without ownership labels, one cost centre for everything, no budgets,
resource requests set during a migration and never revisited, finance seeing only the
invoice total. Fix below.

Two more that matter on platforms: **configuration drift** (production changed by hand,
"to be backported", while Terraform says `ignore_changes = all` and GitOps self-heal is
off, so the repository no longer describes reality) and **production data in lower
environments** (staging refreshed from production backups "for realism", which puts
personal data where access is looser; under FedRAMP it can put the environment inside the
authorisation boundary). Masking is not a fix; generating synthetic data from the schema
at production scale is.

Notice that several of these have *healthy twins*: a release process with a merge review
is not "approval gates everywhere"; a regional database with quarterly restore tests is not
"untested recovery". A review is only credible if it can tell them apart. Calling
something an anti-pattern when the evidence shows the opposite costs you the room.

### Running an architecture review

A review that leads to change has a shape:

1. **Scope and inputs.** What system, which documents, which data. Read the documents
   against reality: a design doc says what was intended; manifests, Terraform, logs and
   metrics say what is true. Where they disagree, that is itself a finding.
2. **Current state, target state, gap.** Current state is what exists, not the approved
   diagram. Target state is realistic under the organisation's constraints, not "every
   best practice". The gap is the list of findings.
3. **Findings with evidence.** Each finding names the problem, points at the evidence
   (file and line, metric, incident), states the impact, and proposes a remediation with
   its dependencies. No evidence, no finding.
4. **Severity and order.** Security and compliance first (a leaked key is exploitable
   today), then what causes incidents, then what costs the most time or money. Note
   dependencies: you can't release services independently until they stop sharing tables.
5. **Socialise before presenting.** Walk each owning team through their findings first.
   Nobody should learn about a "high" finding on their service from a slide.

### Technical debt, chosen deliberately

**Technical debt** is the running cost of past decisions: hours spent working around them,
incidents they cause, upgrades they block. Like financial debt it has **principal** (the
cost to fix) and **interest** (the ongoing cost of not fixing). Some debt is reckless
(nobody knew); some is deliberate and sensible (ship now, fix next quarter, and write it
down).

Make it deliberate:

- **Keep a debt register.** For each item: what it is, its interest (hours per month,
  incidents, risk), the decision (pay now, schedule, or accept), and a date to revisit.
  Accepting debt is a legitimate decision when the interest is low and the principal high;
  an accepted item with no revisit date is just forgotten debt.
- **Weigh it unevenly.** Security and compliance debt outranks everything; then the items
  with the highest interest. A new capability (workload identity, say) can turn yesterday's
  normal practice (static keys) into debt overnight.
- **Record the why.** An **architecture decision record** (ADR) captures the context,
  the options, the decision and the consequences, including the constraints that forced a
  sub-optimal choice and what would make you revisit it. Future reviewers judge the
  decision by its context, not by hindsight.
- **Refactor by default, rewrite rarely.** Rewrites split effort between a neglected old
  system and a new one with no users, and lock in big decisions when you know least.
  Rewrite only when no incremental path reaches the target.
- **Budget for it.** A fixed share of each sprint, or a ranked debt backlog reviewed in
  planning. Deferred debt doesn't stay the same size.

### Migrations without a big bang

The **strangler fig** pattern replaces a system piece by piece: put a routing layer in
front (an API gateway or the ingress), move one route or capability at a time to the new
implementation, and retire the old code when nothing routes to it. For shared data, pair it
with expand and contract, and with **change data capture** or events when two systems must
stay in step during the move. Each step is small, reversible and delivers something, so the
migration can pause when priorities change without leaving a half-built replacement.

### Cost: requests, usage and waste

On Kubernetes you pay for **nodes**, and the scheduler packs pods by their **requests**,
not by what they use. So the cost of a workload is driven by its requests, and the gap
between requests and real usage is the waste you can recover:

- **Over-requesting.** A pod requesting 2 cores that uses 0.35 at p95 holds 1.65 cores of
  node capacity nobody else can schedule onto. Compare requests with a high percentile of
  usage (p95 or p99) plus headroom, not with the average.
- **Idle workloads.** Non-production environments nobody has called in a month, proofs of
  concept left running, load-test runners scaled up for an event. Scale them to zero
  (schedules, leases with an expiry, kube-green or KEDA), or delete them.
- **Commitments and spot.** Committed-use discounts (GCP) and Savings Plans (AWS) trade a
  1- or 3-year commitment for 20-55% off steady usage; spot capacity is 60-90% off for work
  that tolerates interruption. Commit to the baseline you will certainly use, not to
  today's inflated requests.
- **Allocation.** Costs land on teams only through labels (namespaces, workloads) and
  tags (cloud resources). Enforce them at admission and in IaC, and report the unlabelled
  remainder as "unallocated", because a large unallocated share is itself a finding.
- **Showback, then chargeback.** Showing teams their costs next to their usage changes
  behaviour; billing them is a finance decision that comes later, if at all.
- **Unit cost.** Cost per request, per order or per active service separates growth from
  waste.

**FinOps** is the ongoing practice (engineering, finance and product together) of making
these trade-offs; it is not a one-off cost-cutting exercise. The platform's part is to make
cost visible by default and the efficient choice the easy one.

## Try it

From `challenge/`, before `./setup.sh` even:

```bash
ls -R pack
cat pack/taxonomy.md
grep -n "DB_\|LOG_LEVEL" pack/manifests/*.yaml
grep -rn "ignore_changes\|selfHeal\|service_account_key" pack/
```

Each `grep` hit is a candidate piece of evidence. Ask of each one: which anti-pattern does
this support, if any, and is there anything elsewhere in the pack that contradicts it?

Compute the waste of one workload by hand. `orders-prod/orders-api` requests 2 cores and
4 GiB per replica, uses 0.35 cores and 1.1 GiB at p95, and runs 6 replicas:

```bash
python3 -c '
cpu = max(0, 2 - 1.2 * 0.35) * 6
mem = max(0, 4 - 1.2 * 1.1) * 6
print(f"{cpu:.2f} cores and {mem:.2f} GiB requested but not needed")'
```

Then price it with `pack/metrics/pricing.json`, minding the committed-use discount for its
node pool.

## Common mistakes

- **Pattern-matching on keywords.** "Retries" in a manifest is not a retry storm if they
  are bounded with backoff; "backups" is not untested recovery if restores are logged.
- **Evidence from the design doc only.** Design docs describe intentions. The manifests,
  logs and metrics are where the truth is.
- **Averages for sizing.** Right-sizing to mean usage gets pods OOM-killed at peak; use a
  high percentile plus headroom.
- **Ignoring discounts.** Waste on committed capacity is cheaper per unit than on-demand
  waste, but it is still waste, and over-committing locks it in.
- **"We'll rewrite it."** The rewrite has no users until it reaches parity, and parity keeps
  moving.
- **A debt register with no dates.** Accepted debt without a revisit date is forgotten debt.

## AWS ↔ GCP

| Need | GCP | AWS |
|---|---|---|
| Commitment discounts | Committed use discounts (resource- or spend-based) | Savings Plans, Reserved Instances |
| Interruptible capacity | Spot VMs | Spot Instances |
| Per-namespace cost in Kubernetes | GKE cost allocation (labels in the billing export) | split cost allocation data for EKS |
| Rightsizing advice | Recommender (VM and GKE workload recommendations) | Compute Optimizer |
| Keyless CI to cloud | Workload Identity Federation | IAM OIDC identity providers (IAM roles for the CI) |

## Check yourself

1. Three services share a release train and one Argo CD application with sync waves. Which
   anti-pattern is this evidence of, and what is usually the root cause?
2. A design doc says "clients retry". When is that an anti-pattern, and what would you look
   for to decide?
3. Give the order of steps in an expand-and-contract migration of a column that billing
   writes into the orders table.
4. A workload requests 4 cores, uses 3.9 at p95, and is a nightly batch job with no HTTP
   traffic. Is it waste? What about a staging service with zero requests in 30 days?
5. When is accepting technical debt the right decision, and what must the register record?
6. Why is "unallocated" spend a finding in its own right?

<details>
<summary>Answers</summary>

1. A distributed monolith. Usually a shared database (one schema, migrations that all
   services depend on) plus synchronous coupling, so no service can change alone.
2. When retries are unbounded or immediate (no backoff, no limit, no timeout), and when
   retries multiply across layers. Look for client timeouts, a retry cap, jittered
   exponential backoff, and whether every layer retries.
3. Add the new structure (an invoices table or billing's own schema) and an API or event;
   make billing write to both; backfill; move readers to the new source; stop writing the
   old column; drop it. Each step ships on its own.
4. Not waste: usage at p95 plus headroom exceeds the request, and "no HTTP traffic" means
   nothing for a batch job. The staging service with no traffic for 30 days is idle: all of
   its requested capacity is waste until someone needs it.
5. When the interest is low relative to the principal and the risk is understood, for
   example an old but supported runtime in an internal job. The register records the item,
   the interest, the decision, who owns it and the date to revisit.
6. Because spend nobody owns is spend nobody will reduce, and it usually hides the oldest
   and least-maintained workloads. Its size measures how well ownership labelling works.

</details>

## Further reading

- *Cloud Native Anti-Patterns* (Bachlmayr, Ziegelaar, Blockley, Zivic): ch 1 (common
  misunderstandings), ch 2 (strategy, the 7 Rs, service catalogs), ch 4 (FinOps: tagging,
  committed spend, non-obvious costs), ch 7 (strangler fig, statelessness, coupling and
  cohesion), ch 8 (data stores, production data in lower environments), ch 10
  (observability anti-patterns), ch 12 (migration planning), ch 14 (red flags, current and
  target state, findings and estimates).
- *Platform Engineering for Architects* (Korbacher, Grabner, Lipsig): ch 8 (cost
  management, tags, utilisation, scale to zero), ch 9 (choosing technical debt, the
  assessment ledger, build vs buy, refactor vs rewrite, ADRs).
- *Effective Platform Engineering* (Oliver, Cheneweth, Chankramath, Alvarez): ch 2 (cost
  control by domain boundary instead of approval gates), ch 9 (architecture changes to
  support scale).
- Martin Fowler, "StranglerFigApplication" and "ParallelChange" (expand and contract), at
  martinfowler.com.
- FinOps Foundation, [FinOps framework](https://www.finops.org/framework/).
- Google Cloud: [GKE cost allocation](https://cloud.google.com/kubernetes-engine/docs/how-to/cost-allocations),
  [committed use discounts](https://cloud.google.com/docs/cuds),
  [Workload Identity Federation](https://cloud.google.com/iam/docs/workload-identity-federation).
- Michael Nygard, "Documenting Architecture Decisions" (2011), the original ADR format.
