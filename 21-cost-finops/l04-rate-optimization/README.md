# l04 Rate optimization: committed use discounts, sustained use, Spot, and when not to commit

By the end you can explain how GCP's resource-based and spend-based committed use
discounts, sustained use discounts and Spot VMs lower the price you pay, compute a
commitment's coverage, utilization and savings from hourly usage, find the commitment level
that saves the most, and say when committing is the wrong move.

## Why it matters on a platform team

Rate is the half of *spend = usage × rate* that a central team owns (l01). For a GKE
platform it is mostly node capacity: the pools every team's pods run on. A commitment bought
against the fleet's steady baseline can take a third or more off the biggest line on the
bill without anyone changing a manifest; a commitment bought badly is a contract to pay for
nothing for three years. The platform team sees the usage curve, knows which machine series
are about to change, and is usually the one asked "how much should we commit?"

## Concepts

### The rate levers on GCP

| Lever | What you give | What you get | Applies to |
|---|---|---|---|
| **On-demand** | nothing | list price, per second | everything |
| **Sustained use discount (SUD)** | nothing (automatic) | a discount that grows with how much of the month eligible resources ran | some older and general-purpose machine series only |
| **Resource-based CUD** | a commitment to a quantity of vCPU and memory (and optionally GPUs, local SSD) of one machine series in one region, for 1 or 3 years | the deepest discount | Compute Engine VMs, including GKE Standard nodes |
| **Spend-based CUD** | a commitment to a minimum hourly spend on a set of services, for 1 or 3 years | a smaller discount that follows usage across machine series and regions | Compute (the "flexible" CUD), GKE Autopilot, Cloud Run, Cloud SQL and others; check which |
| **Spot VMs** | the right to be interrupted at any time | a large discount, varying by machine type and over time | VMs and GKE nodes for interruptible work |
| **Negotiated pricing** | a contract (committed spend over years) | account-level discounts | the whole bill, by negotiation |

Discount percentages change and differ by machine series. As a rough shape at the time of
writing: resource-based CUDs are up to roughly 55-57% for three years on general-purpose
series (more for memory-optimised), spend-based Compute CUDs are lower (high twenties for one
year, mid-forties for three), and Spot is commonly 60-90% off. Always read the current
pricing pages before quoting a number; the exercises use clearly illustrative figures.

### Sustained use discounts

SUDs are automatic: if an eligible VM (on an eligible machine series) runs a large share of
the month, the later hours get cheaper, up to a maximum discount for running the whole month.
Points to know:

- They show up as `SUSTAINED_USAGE_DISCOUNT` credits (l02).
- They're calculated per region and machine series, combining VMs that run at different
  times into "inferred instances", so stopping and starting doesn't simply reset them; but
  they don't pool across regions or series.
- Many newer series (and E2, and Spot VMs) don't get them at all. Don't plan on SUDs for a
  series without checking, and don't count them twice: usage covered by a CUD doesn't also
  earn a SUD.

SUDs reward doing nothing. CUDs reward planning, and are where the real money is.

### Resource-based CUDs

You commit to, say, 400 vCPU and 1,600 GB of memory of the N2 series in one region for three
years. From then on:

- You pay the **commitment fee** every hour of the term (billed monthly, no upfront
  payment), whether or not anything uses it, and you can't cancel it.
- Each hour, eligible running usage in that region and series (any VM shape, including GKE
  nodes) is covered up to the committed amount and receives a `COMMITTED_USAGE_DISCOUNT`
  credit that cancels its on-demand cost (l02). Anything above the commitment is on-demand.
- vCPU and memory are committed **separately**. Commit to the shape of your fleet in
  aggregate, not to "40 n2-standard-8 VMs".
- Coverage is **per hour**: 400 committed vCPU can't cover 800 vCPU for half the month.
  Unused hours are lost, not banked.
- By default a commitment only covers usage in the project that bought it. With **CUD
  sharing** enabled on the billing account, it can cover eligible usage in any project on
  that billing account, and you choose how the credits are attributed (for example in
  proportion to usage, or to prioritised projects). Central purchase plus sharing is the
  normal pattern for a platform: it covers the combined baseline that no single team has.
- Commitments can be set to **auto-renew**; otherwise they simply end, and the next month's
  net cost rises with nobody having changed anything.

### Spend-based CUDs

Instead of vCPUs of one series, you commit to an hourly amount of spend (Google's docs
describe exactly how the amount is expressed for each product; read them before buying).
The Compute flexible CUD applies across most general-purpose and compute-optimised series and
across regions. The trade: a smaller discount for **flexibility**. That is the right trade
when:

- you're about to change machine series (a migration to a newer generation would strand a
  resource-based commitment);
- usage moves between regions;
- the workload runs on serverless or Autopilot products where you don't pick machines.

Google has been changing how spend-based commitments are billed and represented in the
billing export; check the current docs for your products.

### Spot VMs

Spot VMs are spare capacity at a deep discount. Google can stop them at any time with about
**30 seconds** of notice, and there is no guarantee you'll get them back soon. On GKE, Spot
node pools carry the label `cloud.google.com/gke-spot=true`; taint them so only workloads that
tolerate interruption land there. Fit:

- **Good**: CI runners, batch jobs that checkpoint or retry, stateless services with several
  replicas spread across pools, dev and test.
- **Bad**: single-replica anything, stateful sets with local state, long jobs that restart
  from zero, anything with a hard deadline.

Spot and commitments don't mix: Spot usage isn't covered by CUDs (it's already discounted),
so moving workloads to Spot can leave a commitment unused. Plan both together.

### Coverage, utilization and the waterline

Two numbers describe a commitment, and you need both:

- **Utilization**: of the committed capacity, how much was used.
  `covered hours / (committed units × hours)`. Low utilization means you're paying for
  nothing. Target it high (95%+) from the start.
- **Coverage**: of the eligible usage, how much the commitment covered.
  `covered hours / total usage hours`. Low coverage means money left on the table. It can
  start modest and grow.

Picture the fleet's hourly usage as a chart. Sort the hours from busiest to quietest and you
get a **load duration curve**; draw a horizontal line at the commitment level, the
**waterline**. Below the line is covered; above it is on-demand; the gap between the line
and the curve when usage dips below it is unused commitment.

Where to put the line? Think about each committed unit separately. The k-th vCPU of
commitment costs `(1 - d) × p` every hour (`d` the discount, `p` the on-demand price) and
saves `p` in every hour that usage is at least `k`. So it pays for itself if:

```
fraction of hours with usage ≥ k  >  1 - d
```

With a 55% discount, a unit used more than 45% of hours is worth committing; with 28%, it
must be used more than 72% of hours. Keep adding units while that holds. The best level is
**not** the minimum (too timid) and **not** the average (the units near the average are used
only about half the time), and a deeper discount pushes it higher. Monthly savings at level
`k`, against all on-demand:

```
savings(k) = p × Σ_hours min(usage_h, k)  -  k × hours × p × (1 - d)
```

A small worked example with 10 hours of usage `[4, 4, 5, 6, 6, 6, 7, 8, 9, 10]`, `p = 1`,
`d = 0.4` (a unit must be used in more than 60% of hours):

- level 5: used in 8 of 10 hours (usage ≥ 5), commit it;
- level 6: used in 7 of 10, still above 60%, commit;
- level 7: used in 4 of 10, don't.

So commit 6. Savings: covered `4+4+5+6×7 = 55` unit-hours worth 55, minus `6 × 10 × 0.6 =
36` in fees: 19 per 10 hours. Utilization 55/60 = 92%, coverage 55/65 = 85%.

### Two break-even points

- The **utilization break-even** is the inequality above: a commitment is worth having if
  it's used more than `1 - d` of the time. A 40% unused commitment at a 55% discount still
  saves money; a 40% unused one at a 28% discount loses money.
- The **time break-even**: if a workload might go away, how long must it stay for a commitment
  to pay off? Roughly, the commitment must run long enough that its savings exceed what's
  left to pay after the usage stops. For a three-year term at 55%, usage that stops after a
  year leaves two years of fees with nothing to cover; that's why term length must match how
  long you're sure the usage (and its machine series) will exist.

### When not to commit

- **The usage is about to change shape**: a migration to another machine series (resource
  CUDs strand; consider spend-based), a move to Autopilot or serverless, a rightsizing
  programme that will cut the baseline (commit to what will remain).
- **The usage is about to end**: a system being retired before the term ends.
- **The usage is spiky or part-time**: nightly batch, CI, dev environments that run office
  hours. The fraction-of-hours test fails; use Spot, schedules or autoscaling instead.
- **You don't know the baseline**: no hourly data, or the look-back window includes an
  incident, a one-off load test or usage a previous commitment already covered.

And when **to** commit, even before cleanup is finished: waiting months for a perfect
rightsizing programme means paying on-demand the whole time. Commit to a conservative slice
of the stable baseline now (a quarter of it, say), then **ratchet**: rightsize, re-measure,
commit a little more. **Stagger** purchases (several smaller commitments months apart) so
they don't all expire on one date and so each purchase uses fresher data.

### Who buys, and how it shows up

Commitments are bought centrally, on a regular cadence or when coverage drops below a target
(l06), by a team with a pre-approved budget so a purchase doesn't wait weeks for sign-off.
Tell teams before a purchase lands: credits move between projects with sharing on, and a
team's net cost can drop (or, at expiry, jump) with nothing on their side changing. Report
commitments in money: "we captured 82% of the savings available to us this month" is
clearer to finance than coverage percentages.

## Try it

A sketch of the waterline maths on the 10-hour example, in Python:

```bash
python3 - <<'PY'
u, p, d = [4, 4, 5, 6, 6, 6, 7, 8, 9, 10], 1.0, 0.4
H = len(u)
for k in range(3, 9):
    frac = sum(x >= k for x in u) / H
    covered = sum(min(x, k) for x in u)
    save = covered * p - k * H * p * (1 - d)
    print(f"k={k} used>={k} in {frac:.0%} of hours  savings={save:5.1f}  "
          f"util={covered/(k*H):.0%}  coverage={covered/sum(u):.0%}")
PY
```

Watch savings rise until `k = 6` and fall after; watch utilization fall and coverage rise as
`k` grows. Then sort the challenge's hourly data and plot it (any tool) before computing
anything: you should be able to see roughly where the waterline goes.

## Common mistakes

- **Committing to the average or the peak.** The hours near the average are used only about
  half the time.
- **Planning from daily or monthly totals.** Commitments are matched hour by hour; you need
  hourly (or finer) data.
- **Resource-based commitments on a series you're leaving.** They don't move with you.
- **Assuming CUDs are shared across projects** without enabling sharing on the billing
  account, so the commitment covers one project and wastes the rest.
- **Letting commitments lapse** without auto-renew or a calendar reminder: next month's net
  cost jumps and nobody changed anything (l02).
- **One giant purchase**, all expiring on one date, sized from a look-back window that
  includes usage an earlier commitment already covers.
- **Treating unused commitment as automatic waste.** It's only a loss when the unused share
  is larger than the discount.
- **Spot for stateful or single-replica workloads**, or moving the committed baseline onto
  Spot and stranding the commitment.

## AWS ↔ GCP

| GCP | AWS | Notes |
|---|---|---|
| Resource-based CUD (vCPU and memory of a series, per region, 1 or 3 years, monthly fee) | Standard Reserved Instances (instance family, region or AZ, OS, tenancy) and EC2 Instance Savings Plans (one family in one region) | AWS RIs are matched per instance attributes; GCP CUDs per vCPU and GB, so size flexibility is built in |
| Spend-based / flexible CUD | Compute Savings Plans (EC2, Fargate, Lambda, any region and family) | AWS Savings Plans commit to $/hour of discounted spend |
| Sustained use discounts | none | |
| No upfront payment (monthly) | all, partial or no upfront | AWS's upfront options are a cost-of-capital decision |
| Commitments can't be cancelled; splitting and merging possible | Standard RIs can be sold on the RI Marketplace; Convertible RIs exchanged | |
| CUD sharing and attribution on the billing account | RI and Savings Plan sharing across accounts in the organization (on by default, can be turned off) | |
| Spot VMs, ~30 s notice | Spot Instances, 2-minute notice, rebalance recommendations | |

## Check yourself

1. A 1-year commitment has a 37% discount. What fraction of hours must a committed unit be
   used for it to pay off, and what does that tell you about committing to the average?
2. Your fleet uses between 1,200 and 2,000 vCPU through the day, and you hold a 1,250 vCPU
   commitment. Utilization is 99% and coverage 78%. Is the commitment too big, too small, or
   right, and what would you check next?
3. The analytics team will move its fleet to an Arm-based machine series in six months. Why is
   a resource-based commitment a poor fit, and what fits better?
4. Why doesn't moving the CI fleet to Spot combine well with the existing resource-based
   commitment that covered it?
5. A commitment expired last month. Gross Compute cost fell and net cost rose. Explain both
   movements.
6. Give two reasons to buy a modest commitment now rather than wait until the rightsizing
   programme finishes.

<details>
<summary>Answers</summary>

1. More than 63% (1 - 0.37) of hours. Units near the average level are in use about half
   the time, so committing to the average loses money on its upper part.
2. Too small, probably: near-100% utilization means every committed unit is used almost all
   the time, so the next units up would likely pay off too. Check the fraction of hours above
   1,300, 1,350, 1,400 ... against 1 - d, from hourly data, and whether the baseline is stable for
   the term.
3. It covers one series; once the fleet moves, the commitment covers nothing and is still
   billed for the rest of the term. A spend-based (flexible) commitment follows the usage to
   the new series, or no commitment until after the move.
4. Spot usage isn't covered by CUDs, so the commitment loses the usage it was covering and
   its utilization drops; you pay the fee for nothing. Size the commitment to the baseline
   that stays on regular VMs.
5. Gross fell because the commitment fee SKU stopped being billed. Net rose because the
   `COMMITTED_USAGE_DISCOUNT` credits that cancelled the covered usage also stopped, and the
   lost credits were larger than the fee.
6. Waiting means paying on-demand prices on the stable part of the baseline the whole time;
   a conservative commitment on the part that will survive rightsizing saves money from day
   one; and it builds the purchasing process and trust before larger purchases.

</details>

## Further reading

- *Cloud FinOps*, 2nd ed. (Storment, Fuller): ch 16 (rate levers, volume and time-based
  discounts, Spot), ch 17 (how commitments work: AWS, Azure, GCP resource-based and flexible
  CUDs, sharing), ch 18 (strategy: the waterline, break-even, ratcheting, who pays), ch 22
  (coverage and utilization metrics, measuring in dollars).
- *Cloud Native Anti-Patterns* (Bachlmayr, Ziegelaar, Blockley, Zivic): ch 4 (1-year terms,
  staggered commitments, Spot for interruptible work).
- *Mastering Elastic Kubernetes Service on AWS*, 2nd ed. (Orr): ch 26 (Savings Plans
  against a steady baseline, Spot and commitments together).
- Committed use discounts: <https://cloud.google.com/docs/cuds>
- Resource-based CUDs for Compute Engine: <https://cloud.google.com/compute/docs/instances/committed-use-discounts-overview>
- CUD sharing and attribution: <https://cloud.google.com/billing/docs/how-to/cud-analysis-resource-based>
- Sustained use discounts: <https://cloud.google.com/compute/docs/sustained-use-discounts>
- Spot VMs: <https://cloud.google.com/compute/docs/instances/spot>, and on GKE:
  <https://cloud.google.com/kubernetes-engine/docs/concepts/spot-vms>
- AWS Savings Plans: <https://docs.aws.amazon.com/savingsplans/latest/userguide/what-is-savings-plan.html>
