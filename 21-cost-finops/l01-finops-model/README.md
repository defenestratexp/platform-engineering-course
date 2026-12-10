# l01 The FinOps model: who owns cloud cost, and how to tell good spend from bad

By the end you can explain the FinOps lifecycle (inform, optimize, operate), say which cost
decisions belong to product teams and which to a central team, split shared costs so every
dollar has an owner, choose between showback and chargeback, and use unit cost to decide
whether a rising bill is a problem.

## Why it matters on a platform team

The platform team runs the shared things every bill is built on: clusters, node pools, the
ingress tier, logging, the commitments. So when the bill jumps, the first message lands in
the platform channel. If you can only say "Compute Engine went up", the conversation turns
into a freeze on new projects. If you can say "checkout's cost per order fell 14% while
orders grew 60%; catalog's cost per listing rose 40% and that's the one to look at", it
turns into a decision. This lesson is the vocabulary and the operating model; the rest of the
module is the mechanics behind each sentence.

## Concepts

### What FinOps is, and what it isn't

**FinOps** is the practice of making cloud spending decisions with data, together:
engineering, finance, product and procurement looking at the same numbers often enough to
act on them. The name joins *finance* and *DevOps* because it borrows DevOps' habits:
cross-functional ownership, short feedback loops, small iterative changes.

It is not a savings programme. The goal is the most business value per cloud dollar, which
sometimes means spending more: a migration finished three months early because the team
over-provisioned on purpose, or a managed database that costs more per hour than a VM but
frees two engineers. A practice that only ever reports "we cut 8%" is optimising the wrong
number.

Why cloud needs it when data centres didn't: on-premises, capacity was bought up front,
depreciated over years and reviewed quarterly. Using less saved nothing. In the cloud,
anyone with an API call can spend money, every resource bills by the second, and a forgotten
test cluster costs as much at 3 a.m. as at noon. Procurement gates and quarterly reviews are
far too slow for that. FinOps replaces gates with **visibility and accountability**: show
each team what it spends, close to when it spends it, and make it the team's job.

### The lifecycle: inform, optimize, operate

The FinOps Foundation describes the work as a loop of three phases that never ends:

| Phase | Question | Typical work |
|---|---|---|
| **Inform** | Where is the money going, and who owns it? | billing data pipeline, allocation (labels, projects), showback reports, forecasts, anomaly detection |
| **Optimize** | Where could it go better, and what's the target? | rightsizing and idle-resource findings, commitment coverage targets, unit-cost targets |
| **Operate** | How do we make it happen, repeatably? | processes with owners, automation, guardrails, budgets and alerts, the monthly review |

Three rules of thumb about the loop:

- **Start at inform.** Optimising before allocation is clean means changing things without
  knowing whose they are, and savings nobody can see or credit. Most of a practice's time is
  spent in inform, and that's healthy.
- **Small laps.** Each pass picks a few things worth doing now. Changing tagging, rightsizing
  and commitments in the same month makes it impossible to say which one moved the bill.
- **Maturity is per capability.** A team can be advanced at allocation and just starting on
  forecasting. "Crawl, walk, run" applies to each capability separately, and not everything
  needs to reach "run".

### Who owns what: decentralize usage, centralize rate

The one sentence to remember: **spend = usage × rate**, and the two halves belong to
different people.

- **Usage** (how much you run: sizes, replica counts, idle environments, log volume) belongs
  to the **team that owns the workload**. Only they know why a service is sized the way it
  is and what breaks if it shrinks. A central team that resizes other people's services
  causes incidents and loses trust.
- **Rate** (the price per unit: committed use discounts, negotiated pricing, Spot strategy
  at the fleet level) belongs to a **central team**. Only a central view sees the whole
  estate's steady baseline, and a commitment bought by one team on its own usage covers less
  and strands more than one bought against everyone's combined usage (l04).

The central FinOps function, often part of or next to the platform team, is an **enabling
team**, much like security: it provides the data, the allocation rules, the tooling, the
commitments and the expertise; it doesn't "do cost" for everyone. Its other job is to be
**neutral**: if the biggest spender runs allocation, nobody trusts the numbers, and teams
that don't trust the numbers can't be held to them.

On a platform team specifically you own three things: the **allocation model** for shared
infrastructure (who pays for the cluster, l03), the **rate decisions** for the fleet (l04),
and the **guardrails and defaults** that make the cheap path the easy path (l05, l06).

### Agree on what "a dollar" means

Before any report goes out, settle one definition of cost, or every meeting turns into an
argument about whose number is right. The decisions:

- **List, gross or net.** List price is the published price. **Gross** cost is what the
  usage cost before credits. **Net** cost is after credits: committed use and sustained use
  discounts, promotions, free tier. Teams should see net (l02).
- **Cash or amortized.** If a commitment is paid up front, spread it over the months it
  covers (the matching principle: record a cost in the period you got the value). Otherwise
  the month of the payment looks terrible and the other months look free. On GCP most
  commitments bill monthly, so this matters less than on AWS, but the idea holds for any
  prepayment.
- **Shared costs in or out.** Support plans, the shared cluster's system pods, the logging
  pipeline, the security tooling. Leave them out and every team looks cheaper than it is;
  the central budget quietly absorbs the difference.

**Fully loaded cost** is the target: net, amortized, with shared costs distributed, and
mapped to the org chart. Agree the recipe once and write it down.

### Splitting shared costs

Every shared cost needs a rule. The three common ones:

| Rule | How | When it fits |
|---|---|---|
| **Proportional** | each team gets the share of its own direct cost | costs that grow with usage: support charged as a % of spend, shared cluster overhead |
| **Even** | equal split across the teams | flat costs everyone benefits from equally: a security tool licence |
| **Fixed** | agreed percentages that add up to 100% | anything else, set by negotiation and reviewed yearly |

A worked example: three teams with direct costs of $60k, $30k and $10k share a $5k support
fee proportionally, so they carry $3k, $1.5k and $0.5k, and their fully loaded costs are
$63k, $31.5k and $10.5k. Under an even split each would carry $1,666.67, which is generous
to the big team and punishing to the small one. A fixed, agreed percentage is fine for a
long time; don't build a real-time usage-based split until the simple one has visibly
failed.

### Showback and chargeback

- **Showback**: teams see their (fully loaded) costs; the money still comes out of a central
  budget. Cheap to start, and enough to change behaviour, because the main effect is
  visibility.
- **Chargeback**: the costs move onto each team's own budget or P&L. Needed when finance
  wants departmental P&Ls, or for legal or tax separation; it demands that allocation is
  trusted, because now it moves real money.

Showback usually comes first, and often for a long time. Moving to chargeback is a finance
and executive decision more than a technical one. Chargeback at too fine a grain gets painful:
credits and corrections arrive after the books close, and teams argue over cents.

### Unit economics: is this spend good or bad?

Total spend answers "how much", never "is it OK". A **unit cost** divides cost by a business
output the team controls: cost per order, per 1,000 searches, per active user, per GB
processed. Then:

- spend up, unit cost down: the business grew and the service got more efficient. Good.
- spend up, unit cost flat: growth, at the same efficiency. Usually fine.
- spend flat or down, unit cost up: **efficiency fell**. This is the one a total-spend report
  hides, and the one to investigate.

Pick the unit carefully:

- It should be **an output the team's engineering decisions drive**. Cost per dollar of
  revenue punishes engineering for pricing and marketing decisions (a free tier or a
  promotion raises cost with no revenue).
- It should be **stable**: low volatility, not swung by another team's choices.
- It doesn't need to be perfect. Start with an imperfect unit, and change it when you learn
  more. Finance probably already reports a unit metric to someone; join that dashboard
  instead of inventing one.
- Use **several levels**: company (cloud cost per customer), product (cost per order),
  service (cost per 1,000 requests to one API).

And remember what it leaves out: cloud-only unit cost ignores people, SaaS tools and
licences. It is not total cost of ownership.

### Budgets, forecasts and the "spend panic"

Most companies ignore cloud cost until the monthly bill crosses some line, then panic: a
freeze, a "cut 20%" mandate, a list of offenders. Panics hurt delivery and rarely last.
The defence is to be ready before it happens: allocation everyone trusts, a rolling forecast,
and unit costs that show whether growth is healthy. The FinOps literature calls a deliberate
decision not to optimise yet (because a migration matters more) **informed ignoring**: still
allocate, report, forecast and watch for anomalies, just don't spend engineering time on
optimisation yet. It is a legitimate choice; ignorance isn't.

## Try it

From `challenge/`:

```bash
column -s, -t < data/direct_costs.csv | head -6
python3 -c '
import json; p = json.load(open("data/allocation_policy.json")); print(p["shared_cost_rules"])'
```

Compute one team's unit cost for one month by hand, before any code:

```bash
python3 -c '
d = 42000.00                      # checkout direct cost, 2026-09
print(d / 1_204_000)              # direct cost per order, before shared costs'
```

About 3.5 cents per order. The challenge adds the shared costs and does it for every team
and month.

## Common mistakes

- **Reporting totals only.** One team's growth cancels another's savings, and a team whose
  spend stayed flat while its output halved looks fine.
- **Leaving shared costs in a central bucket.** Every product looks cheaper than it is, and
  nobody owns the cluster overhead.
- **Different definitions of cost in different reports** (gross here, net there, with and
  without shared costs). People stop trusting all of them.
- **A central team resizing other teams' workloads**, or product teams each buying their own
  commitments. Usage is decentralised, rate is centralised.
- **Cost per dollar of revenue as the engineering metric.** A pricing change makes the team
  look worse without anything changing in its code.
- **Starting with chargeback.** Allocation that moves money has to be trusted first;
  showback earns that trust.
- **Treating FinOps as a one-off cost-cutting project.** The waste comes back when the
  attention goes.

## AWS ↔ GCP

The model is cloud-neutral; the building blocks it relies on map like this:

| Concept | GCP | AWS |
|---|---|---|
| Coarse allocation boundary | project, grouped in folders under the organisation | account, grouped in organizational units |
| Fine allocation metadata | labels (key/value on resources and projects) | cost allocation tags (activated per key in Billing) |
| Raw billing data | Cloud Billing export to BigQuery | Cost and Usage Report (CUR 2.0 via Data Exports) to S3, queried with Athena |
| Built-in reports | Cloud Billing reports, cost breakdown, cost table | Cost Explorer |
| Commitments (central rate lever) | committed use discounts, resource-based and spend-based | Savings Plans and Reserved Instances |
| Budgets | Cloud Billing budgets (actual and forecasted thresholds, Pub/Sub) | AWS Budgets (actual and forecasted, budget actions) |

## Check yourself

1. Which half of *spend = usage × rate* should a product team own, which half a central
   team, and why does mixing them up go wrong in each direction?
2. Three teams spend $45k, $35k and $20k directly and share a $8k support fee
   proportionally. What does each carry, and what would an even split give the smallest team?
3. Search's spend rose 25% this quarter and its query volume rose 5%. Checkout's rose 40%
   and its orders rose 60%. Which one do you ask questions about, and what's the question?
4. When would you choose showback over chargeback, and what has to be true before
   chargeback works?
5. Why is "cloud cost as a percentage of revenue" a poor metric to judge an engineering
   team by, and what would you use instead?
6. Your company is mid-migration and leadership says "don't spend time on cost this year".
   What do you still do?

<details>
<summary>Answers</summary>

1. Product teams own usage (sizes, replicas, idle environments) because only they know what
   the workload needs; a central team resizing it causes incidents. A central team owns rate
   (commitments, negotiation) because only the combined baseline across teams is big and
   steady enough to commit to; teams buying their own over-commit and strand discounts.
2. Shares are 45%, 35% and 20%: $3,600, $2,800 and $1,600. An even split gives the smallest
   team $2,666.67, $1,066.67 more than its proportional share.
3. Search: its unit cost (cost per 1,000 queries) rose about 19%. Checkout's cost per order
   fell. The question for search is what it is now running that it wasn't, per query: new
   features, a bigger index, replicas that never scaled back down, a lost discount.
4. Showback when you need behaviour change and trust first, or when finance doesn't run
   departmental P&Ls. Chargeback needs allocation everyone accepts (including shared costs),
   a stable definition of cost, and a finance reason to move money between budgets.
5. Revenue moves for reasons engineering doesn't control (pricing, promotions, free tiers),
   so the metric gets worse with no change in efficiency. Use an output the team's decisions
   drive: cost per order, per request, per active user.
6. Informed ignoring: keep allocation complete, report spend by team, keep a forecast, and
   watch for anomalies, so you know when the decision should be revisited. Just don't spend
   engineering time on optimisation.

</details>

## Further reading

- *Cloud FinOps*, 2nd ed. (Storment, Fuller): ch 1 (definition and principles), ch 2 (why
  cloud needs it, informed ignoring), ch 3 (the central team, personas, the action scale),
  ch 4 (vocabulary, cost avoidance vs savings, fully loaded cost), ch 9 (the lifecycle),
  ch 11 (allocation, shared costs, showback and chargeback), ch 13 (forecasting and
  budgets), ch 24 (working with engineers), ch 26 (unit economics).
- *Cloud Native Anti-Patterns* (Bachlmayr, Ziegelaar, Blockley, Zivic): ch 4 (avoiding bill
  shock, cost-cutting over value).
- *Platform Engineering for Architects* (Korbacher, Grabner, Lipsig): ch 8 (FinOps vs
  one-off cost management, the platform engineer's role).
- FinOps Foundation framework (principles, phases, capabilities, maturity):
  <https://www.finops.org/framework/>
- Google Cloud, cost management overview: <https://cloud.google.com/cost-management>
- Module [15 l03](../../15-platform-engineering/l03-measuring-platforms/) (cost per team as a
  platform metric) and [15 l04](../../15-platform-engineering/l04-anti-patterns-and-tech-debt/)
  (waste from requests vs usage).
