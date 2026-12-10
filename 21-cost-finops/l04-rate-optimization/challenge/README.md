# l04 challenge: the commitment review

**Type:** analysis, graded offline. **Time:** 1.5-2 hours.
**Needs:** Python 3 (for `verify.sh`; analyse in whatever you like).

## The ask

From the head of the platform team:

> Our one commitment, on the web fleet, expires at the end of the month, and finance has
> pre-approved a new round of commitments. Before Thursday's purchase meeting I want to know
> how well the current one did, and for each of our three big fleets what we should buy, how
> much, and what it saves us a month. Read what the fleet owners told us; I don't want to
> buy something we can't use next quarter.

## Setup

```bash
./setup.sh      # copies starter/commitments.json to work/commitments.json
```

`data/` (read-only):

| File | What it is |
|---|---|
| `web.csv`, `batch.csv`, `ci.csv` | each fleet's vCPU in use, every hour of November 2026 (720 hours) |
| `pricing.json` | illustrative on-demand price per vCPU-hour, discounts for each instrument and term, Spot terms, the existing commitment |
| `plans.md` | what each fleet's owner says about its future |

To keep the arithmetic in one dimension, each fleet is priced per **vCPU-hour** only
(memory is folded into that price).

## Contract: `work/commitments.json`

```json
{
  "existing": {
    "coverage_pct": 0.0,
    "utilization_pct": 0.0,
    "savings_usd": 0.0,
    "unused_commitment_usd": 0.0
  },
  "fleets": {
    "web":   {"plan": "...", "commit_vcpu": 0, "monthly_savings_usd": 0.0},
    "batch": {"plan": "...", "commit_vcpu": 0, "monthly_savings_usd": 0.0},
    "ci":    {"plan": "...", "commit_vcpu": 0, "monthly_savings_usd": 0.0}
  }
}
```

With `p` the on-demand price per vCPU-hour, `u_h` a fleet's usage in hour `h`, and a
commitment of `k` vCPU at discount `d` (the committed amount is billed at `(1 - d) × p` per
vCPU every hour; usage up to `k` each hour is covered, the rest is on-demand):

- **existing** (the current commitment on web, November):
  - `coverage_pct`: covered vCPU-hours as a percentage of all of web's vCPU-hours;
  - `utilization_pct`: covered vCPU-hours as a percentage of committed vCPU-hours;
  - `savings_usd`: November's cost all on-demand minus November's cost with the commitment;
  - `unused_commitment_usd`: what the committed but unused vCPU-hours cost.
- **fleets**: the replacement plan for each fleet, as if bought for a month like November.
  - `plan`: one of `resource-1y`, `resource-3y`, `spend-1y`, `spend-3y`, `spot`, `none`:
    the instrument and term that fit the fleet given `plans.md`. For a spend-based plan,
    express the commitment in **vCPU-equivalents** of today's usage (the same `k` and `d`
    arithmetic, with the spend-based discount).
  - `commit_vcpu`: the commitment level, a whole number; `0` for `spot` and `none`.
  - `monthly_savings_usd`: what that plan saves in a month like November against running the
    fleet entirely on-demand. For `spot`, price every vCPU-hour at the Spot discount, and
    add `spot_rerun_overhead` (0.10 = 10% more vCPU-hours) for work lost to preemptions.

Percentages within 0.1 points, money within $1 or 0.5%. A commitment level counts if it
saves within 0.5% of the best level for that plan; your `monthly_savings_usd` must be what
**your** level saves.

## Done when

`./verify.sh` prints PASS. A wrong plan is reported without saying which plan is right.

## Rules

- No AI assistance. The tutorial, the data and `plans.md` are all you need.
- Before computing, sort each fleet's hours and sketch (or plot) its load duration curve.
  Mark where you expect each commitment level to land, and write it in `MY-NOTES.md`.
- Don't edit `verify.sh`, `answers.dat` or `data/`.

## Clean up

Nothing to tear down. Delete `work/` to start over.
