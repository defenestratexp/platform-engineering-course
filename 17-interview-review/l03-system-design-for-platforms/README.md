# l03 System design for platforms: running the discussion

By the end you can run a platform design discussion from a one-line prompt to a reviewed
plan: pin down requirements and constraints, set SLOs, size the thing with arithmetic you
can defend, find the failure modes before the reviewers do, lay out the trade-offs, and
propose a migration that can be rolled back at every step.

## Why it matters on a platform team

A platform team's designs are used by every other team, so its mistakes multiply. A staff
engineer is expected to lead these discussions: in an interview loop's design round, in an
architecture review, and in the hallway when someone asks "could we just run one big
cluster?". What separates a strong design discussion from a weak one is rarely the boxes on
the diagram. It's the questions asked before drawing, the numbers, and the honesty about
what breaks.

## Concepts

### The shape of the discussion

Use the same order every time. It keeps you from designing before you know the problem,
and it gives the interviewer or the review a structure to follow.

1. **Requirements.** What must it do (functional), and how well (non-functional:
   availability, latency, scale, security, cost)? Ask who the users are and what they do
   today. Write the answers down where everyone can see them.
2. **Constraints.** What you can't change: the cloud and the existing tools, compliance
   regimes, budget, team size, deadlines, what must keep working during the change.
   Constraints eliminate most of the design space; naming them early saves the room an hour.
3. **SLOs.** Turn the non-functional requirements into numbers with a measurement: an SLI
   (good events over valid events) and an objective over a window. Ask what *users* would
   notice, not what is easy to measure.
4. **Capacity.** Estimate the load and size the system: requests per second, bandwidth,
   storage, the number of replicas, and the error budget in minutes. Round numbers, shown
   working, stated assumptions.
5. **Architecture.** Now the boxes: components, where they run, the data path on the happy
   path and on failure. Prefer managed and boring; spend novelty only where the requirement
   forces it.
6. **Failure modes.** For each component and each dependency: what if it's slow, down,
   wrong, or overloaded? What is the blast radius, how do you detect it, and what limits it?
7. **Trade-offs.** Every significant decision had an alternative. Say what it was and why you
   didn't pick it. A design with no trade-offs hasn't been examined.
8. **Migration and rollback.** How do you get from today to the design without a big bang,
   and how do you get back at each step?

Then **open questions**: what you'd need to find out before committing. Ending with honest
open questions reads as seniority, not weakness.

### Asking the questions that change the design

Spend the first ten minutes asking. The useful questions are the ones whose answer would
change what you build:

- *Scale and growth*: how many clusters, services, teams, requests? Growing how fast?
- *Tenancy*: one team or hundreds? Trusted or not? Who pays?
- *Failure tolerance*: what happens to users if this is down for a minute? An hour? Is
  degraded acceptable?
- *Consistency*: can readers see stale data? For how long?
- *Change*: who changes it, how often, and how is a bad change undone?
- *Existing state*: what runs today, what can't move, and who depends on it?

### Capacity arithmetic you can defend

Interviewers don't need precise numbers; they need to see you can get to the right order of
magnitude quickly and that your sizing follows from it. A worked example: an internal
metrics pipeline for 400 services.

- 400 services × 30 Pods each × 2,000 active series per Pod = **24 million series**.
- Scraped every 30 s: 24M / 30 = **800k samples per second**.
- At about 1.5 bytes per sample after compression: 800k × 1.5 × 86,400 ≈ **104 GB per day**,
  so 30 days ≈ **3.1 TB**, plus replication.
- If one ingester handles 150k samples/s: 800k / 150k = 5.3 → **6 ingesters**, plus one for
  N+1 and a replication factor on top.

Useful anchors: a day is 86,400 s (call it 10^5); a month of 99.9% allows 43.2 minutes,
99.95% allows 21.6, 99.99% about 4.3; 1 Gbps moves 125 MB/s. Always size for **peak**, and
for **N+1** (or N+2 across zones) so a single failure at peak is invisible.

### Failure modes: think in blast radius

For every failure, three columns: **blast radius** (one Pod, one node, one cluster, one
region, every team), **detection** (the metric, probe or alert that tells you, ideally
before users do) and **mitigation** (what limits the damage automatically, and what the
on-call does). Good designs push blast radius down: cells, regional independence,
per-tenant limits, staged rollouts. Look especially for:

- **Shared dependencies** that every region or tenant needs (a global control plane, one
  secrets backend, one registry): they turn regional designs back into global failures.
- **Self-dependencies**: the platform needing itself to recover (the GitOps controller
  deploying its own fix, the secrets service needing a secret to start).
- **Thundering herds**: everything restarting, re-pulling, re-authenticating or re-syncing
  at once after a recovery.
- **Bad changes**, the commonest cause of outages: how a bad config, policy or version is
  contained and undone.

### Trade-offs, stated plainly

Write trade-offs as a table: the decision, what you chose, the alternative, and why. The
common platform ones: managed vs self-run, one big cluster vs many, push vs pull (GitOps),
central vs per-team ownership, consistency vs availability, build vs buy, enforce at
admission vs detect after. The "why" should reference a requirement or constraint you
wrote down earlier; that's what makes the design hang together.

### Migration: phases with exits and a way back

A platform migration touches running production, so it moves in phases. Each phase has a
**scope** (which tenants, clusters or regions), **exit criteria** (measurable: SLOs held for
N days, adoption above X%, incidents zero) and a **rollback** (the exact step that returns
to the previous state, and how long it takes). Start with the least critical, most
willing tenant; keep the old path working until the new one has earned trust; remove the
old path last, as its own phase.

### Worked design 1: a multi-region GKE fleet with GitOps

*Prompt: run 400 services across three regions, each team deploying many times a day.*

- **Requirements**: regional independence (a region can fail without the others noticing),
  one way to deploy, tenant isolation, cluster upgrades without app downtime.
- **Numbers**: 400 services × 3 regions × ~10 Pods ≈ 12,000 Pods; at 30 Pods per node,
  ~400 nodes, so 2-3 clusters per region keeps each well inside the per-cluster envelope and
  limits blast radius.
- **Architecture**: a fleet of regional clusters, all built by the same Terraform modules;
  a GitOps controller per region (or a central one with per-region shards) syncing from a
  config repo; ApplicationSets generating one application per service per cluster from
  cluster labels; a multi-cluster gateway for global ingress; workload identity for cloud
  access.
- **Failure modes**: a bad commit synced to every cluster at once (mitigate with
  progressive sync by region and wave, with automatic pause on SLO burn); the GitOps
  controller down (running apps unaffected; deploys queue; alert on sync lag); a region
  lost (global load balancing drains it; capacity in the others sized for N-1 regions).
- **Trade-offs**: per-region controllers (isolation) vs one central controller (one view);
  many small clusters (blast radius, more upgrades) vs few big ones (efficiency).
- **Migration**: onboard services region by region, starting with stateless internal
  services; keep the old pipeline able to deploy until each service has had a clean month.

### Worked design 2: a secrets platform

*Prompt: replace secrets in CI variables and Kubernetes Secrets with a managed platform.*

- **Requirements**: no long-lived static credentials; per-service access; rotation without
  redeploys; audit of every read; secrets available during a provider outage.
- **Numbers**: 400 services × 5 secrets, rotated every 30 days, read at Pod start: reads
  peak during fleet restarts, not in steady state. A full fleet restart of 12,000 Pods over
  10 minutes is 20 Pod starts per second, 100 secret reads per second at 5 secrets each:
  size the backend and the client cache for the herd, not the average.
- **Architecture**: a cloud secret manager as the source of truth; workload identity for
  authentication (no bootstrap secret); a sync operator or CSI driver that mounts secrets as
  files, refreshing them in place; dynamic database credentials where the database supports
  them.
- **Failure modes**: secret manager unavailable at Pod start (cache last-known values on
  the node or in a synced Kubernetes Secret, so restarts survive an outage); a bad rotation
  (dual-version overlap: new and old valid together until all consumers have reloaded);
  a leaked credential (short TTLs limit the window; audit logs show who read it).
- **Trade-offs**: synced Kubernetes Secrets (resilient, but secrets live in etcd) vs CSI
  direct mounts (nothing in etcd, but Pod start depends on the backend).
- **Migration**: inventory existing secrets by scanning; move one namespace at a time;
  rotate everything that was ever in CI variables as you move it.

### Worked design 3: a self-service environment platform

*Prompt: let any team create a production-like environment for a branch in minutes.*

- **Requirements**: one request (a CRD, a portal form or a pull-request label) creates a
  namespace, the service and its dependencies, with data seeded; environments expire; cost
  is attributed to the team.
- **Numbers**: 120 teams × 3 open environments × 6 Pods ≈ 2,200 Pods; scale-to-zero after
  hours cuts node hours by about two thirds.
- **Architecture**: a platform API (an `Environment` CRD) reconciled by an operator that
  creates the namespace, quota, network policy and GitOps application; managed databases
  replaced by in-cluster ones from snapshots of scrubbed data; a TTL controller.
- **Failure modes**: runaway creation (per-team quota on environments and on resources);
  orphaned cloud resources (owner references and a reaper that compares cloud inventory with
  CRDs); production data leaking into test (only scrubbed snapshots are reachable).
- **Trade-offs**: a namespace per environment (cheap, fast) vs a cluster per environment
  (stronger isolation, slow and costly).
- **Migration**: start with one team's preview environments, then make it the default path
  in the service template.

### Worked design 4: an internal AI-tool gateway

*Prompt: every team wants to call hosted language models and agent tools; security wants
control.*

- **Requirements**: one endpoint for every model provider; per-team identity, quotas and
  cost attribution; prompt and response logging with redaction; a policy layer on which
  tools agents may call; failover between providers.
- **Numbers**: 300 engineers' assistants plus 20 production features; 50 requests per
  second at peak, averaging 3,000 input and 500 output tokens: 150k input tokens per
  second. At a few seconds per response, concurrency is in the hundreds, so connection
  pools and streaming matter more than CPU.
- **Architecture**: a stateless gateway service (behind the existing ingress) that
  authenticates with workload or user identity, applies quotas and policy, redacts, routes
  to a provider, streams the response back, and emits usage and traces; a tool registry
  exposing approved internal tools through one protocol; logs to the existing pipeline with
  a short retention.
- **Failure modes**: a provider outage or rate limit (fail over to a second provider for
  compatible models; shed lowest-priority traffic first); runaway agent loops (per-identity
  budgets in tokens and tool calls); sensitive data sent out (redaction and allowlisted
  destinations, with an audit trail); the gateway itself down (it is on the path of
  production features, so it gets the same SLO and multi-zone deployment as any tier-1
  service).
- **Trade-offs**: a central gateway (control, cost visibility) vs each team calling
  providers directly (speed, no shared bottleneck); logging full prompts (debuggability)
  vs only metadata (privacy).
- **Migration**: put the existing direct callers behind the gateway in pass-through mode,
  then turn on quotas, then policy, one team at a time.

## Try it

Pick one of the 13 prompts in [`drills/system-design/`](../drills/system-design/) and run
the first 15 minutes only, on paper, with a timer:

1. Five minutes: write the questions you would ask, and assume answers.
2. Five minutes: write the capacity numbers with the working.
3. Five minutes: list six failure modes with blast radius, detection and mitigation.

Expect the capacity step to expose assumptions you didn't know you made. That's the point;
write them under open questions.

## Common mistakes

- **Drawing before asking.** The interviewer had a requirement in mind; you designed for a
  different one.
- **Numbers without working.** "We'll need about 50 nodes" is unchallengeable and therefore
  unconvincing. Show the multiplication.
- **Sizing for the average.** Platforms fail at the peak: Monday morning, the fleet upgrade,
  the recovery after an outage.
- **Only happy-path architecture.** Ten minutes on boxes and zero on failure reads as
  inexperience, however good the boxes are.
- **A migration with no rollback**, or a rollback that is "redeploy the old thing" with no
  idea how long it takes.
- **Inventing novel infrastructure.** A custom cache, scheduler or secrets store where a
  managed one exists needs a requirement that forces it.

## Check yourself

1. Why do constraints come before architecture, and give two examples that eliminate whole
   designs.
2. A service must hit 99.95% over 30 days. How many minutes of full outage is that, and
   what does it imply about a release process that takes 15 minutes to roll back?
3. What makes a failure-mode row useful, beyond naming the failure?
4. Give two places where a "regional" platform design quietly becomes global.
5. What does each migration phase need besides a scope?

<details>
<summary>Answers</summary>

1. Because they remove options cheaply, before anyone gets attached to a design. "Must run
   on the existing GKE fleet" eliminates a new orchestrator; "five engineers" eliminates
   building and operating a custom distributed store; "data must stay in the EU" eliminates
   a global single-region backend.
2. 21.6 minutes. One bad release that takes 15 minutes to roll back uses most of the month's
   budget, so the release process needs faster detection and rollback (canaries, automatic
   pause) or the SLO is not credible.
3. The blast radius (how many users or teams), how it is detected (ideally before users
   notice), and the mitigation (automatic limit plus the human action). A failure with no
   detection is a future incident with no alert.
4. Shared dependencies every region needs: a single global control plane or GitOps
   controller, one secrets or identity backend, one image registry, a global configuration
   rollout that hits all regions at once.
5. Measurable exit criteria (what must be true to move on) and a rollback (the exact step
   back and how long it takes).

</details>

## Further reading

- *Cracking the Kubernetes Interview* (Vedmich, Dovnar): ch 13 (availability vs reliability
  vs resiliency, the cost of each extra nine, control plane and etcd HA), ch 18 (taking an
  absurd prompt apart: clarify, decompose, reason about limits).
- *Site Reliability Engineering* (Google): ch 3, "Embracing Risk", and ch 4, "Service Level
  Objectives", free at [sre.google/sre-book](https://sre.google/sre-book/service-level-objectives/).
- *The Site Reliability Workbook* (Google): ch 2, "Implementing SLOs".
- *Platform Engineering for Architects* (Korbacher, Grabner, Lipsig): ch 2 (reference
  architectures, the six-plane model), ch 6 (self-service and tenancy), ch 9 (ADRs, build vs
  buy).
- *Effective Platform Engineering* (Oliver, Cheneweth, Chankramath, Alvarez): ch 7 and ch 8
  (Kubernetes as the platform control plane, the namespace and teams APIs).
- Course lessons: [09/l04](../../09-managed-kubernetes-cloud/l04-multi-region-and-fleet/),
  [07/l03](../../07-kubernetes-production/l03-secrets-management/),
  [15/l02](../../15-platform-engineering/l02-platform-architecture-and-control-planes/),
  [16/l04](../../16-ai-assisted-engineering/l04-guardrails-and-safe-agentic-workflows/), and
  the 13 prompts with a rubric in [drills/system-design](../drills/system-design/).
