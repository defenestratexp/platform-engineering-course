# l01 challenge: the bill is up 28%. Is that bad?

**Type:** build to a contract (a showback report, graded offline). **Time:** 1-1.5 hours.
**Needs:** Python 3 (for `verify.sh`; do the analysis in anything: Python, SQL, a
spreadsheet).

## The ask

From the VP of engineering, the morning after the finance review:

> Cloud spend is up 28% since September and the CFO wants a freeze on new projects. Before
> I agree to anything I want the real picture: what each product team actually costs,
> shared platform costs included, and whether each team is getting more or less efficient.
> Use the allocation policy finance and the platform team agreed last quarter. I need to
> know which teams to talk to, and I don't want to punish a team for growing.

## Setup

```bash
./setup.sh      # copies starter/showback.json to work/showback.json
```

`data/` (read-only):

| File | What it is |
|---|---|
| `direct_costs.csv` | each product team's direct net cost per month (already allocated from its projects, net of discounts) |
| `shared_costs.csv` | shared costs per month: the support plan, the shared GKE platform (system pods, ingress, monitoring), security tooling |
| `allocation_policy.json` | how each shared cost is split, the product teams, and the band for "flat" |
| `drivers.csv` | each team's business volume per month, and its unit |

## Contract: `work/showback.json`

```json
{
  "fully_loaded": {"2026-09": {"checkout": 0.0, "...": 0.0}, "2026-10": {}, "2026-11": {}},
  "unit_cost":    {"2026-09": {"checkout": 0.0, "...": 0.0}, "2026-10": {}, "2026-11": {}},
  "total_change_pct": 0.0,
  "verdicts": {"checkout": "improving", "...": "flat"}
}
```

- **`fully_loaded`**: for every month and product team, the team's direct cost plus its
  share of every shared cost that month, split with the rule `allocation_policy.json` gives
  that item. Every dollar of shared cost lands on a product team.
- **`unit_cost`**: fully loaded cost divided by the team's driver `volume` that month, in
  dollars per unit as `drivers.csv` states it (no rescaling).
- **`total_change_pct`**: the change in the sum of all teams' fully loaded cost from the
  first month to the last, as a percentage (`12.5` means +12.5%).
- **`verdicts`**: per team, compare the last month's unit cost with the first month's. More
  than `flat_band_pct` higher is `worsening`, more than `flat_band_pct` lower is
  `improving`, anything in between is `flat`.

Money within $1, unit costs within 0.5%, percentages within 0.1 points.

## Done when

`./verify.sh` prints PASS. It reports how many verdicts are wrong, not which.

## Rules

- No AI assistance. The tutorial and the data are all you need.
- Before computing anything, guess each team's verdict from the raw spend change alone and
  write the guesses in `MY-NOTES.md`. Compare after.
- Don't edit `verify.sh`, `answers.dat` or `data/`.

## Clean up

Nothing to tear down. Delete `work/` to start over.
