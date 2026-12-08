# l04 challenge: an architecture review of the Kestrel platform

**Type:** build to a contract (a structured review, graded offline). **Time:** 2-3 hours.
**Needs:** Python 3 (for `verify.sh`; your cost analysis can use any language or a
spreadsheet).

## The ask

From the VP of engineering:

> You're three weeks in. Before the planning offsite I want an independent review of
> Kestrel, the platform under orders, billing and shipping. The design doc says it's fine;
> the incident list says otherwise. Tell me which anti-patterns we actually have, with
> evidence I can check, what we waste on capacity per team each month, and which debt
> you'd pay now versus live with. Don't pad it: a finding the evidence doesn't support
> costs you credibility with the teams.

## Setup

```bash
./setup.sh      # copies starter/review.json to work/review.json
```

`pack/` is the review pack (read-only):

| Path | What it is |
|---|---|
| `design.md` | the approved design overview |
| `taxonomy.md` | the anti-pattern IDs to use (AP-01 to AP-16). Not all are present |
| `manifests/` | the namespaces, the three APIs' Deployments, the Argo CD release application |
| `terraform/` | the cluster, database, IAM and staging-refresh Terraform |
| `ops/` | the namespace runbook, the production hotfix log, the restore-test log |
| `metrics/usage.csv` | 30 days of requests and p95 usage per workload |
| `metrics/pricing.json` | prices per node pool, with committed-use discounts |
| `metrics/incidents.csv` | last quarter's incidents |

## Contract: `work/review.json`

```json
{
  "findings": [
    {"id": "AP-xx", "evidence": ["design.md:29-33", "manifests/orders-api.yaml:27"],
     "severity": "high", "recommendation": "..."}
  ],
  "cost": {
    "waste_usd_by_team": {"<team>": 0.0, "unallocated": 0.0},
    "total_waste_usd": 0.0,
    "idle_workloads": ["<namespace>/<workload>"]
  },
  "debt_register": [
    {"item": "...", "decision": "pay-now", "interest_hours_per_month": 0, "revisit_by": "YYYY-MM-DD"}
  ]
}
```

**Findings**

- One finding per anti-pattern you believe the pack shows, `id` from `pack/taxonomy.md`.
- `evidence`: one or more pointers `<path>:<line>` or `<path>:<start>-<end>`, paths
  relative to `pack/`, a range at most 11 lines long. Every pointer must exist. For a
  finding to count, **at least one pointer must land on a line that actually shows that
  anti-pattern**.
- `severity`: `high`, `medium` or `low`. `recommendation`: what you'd do (10+ characters).
- **Scoring:** supported findings (a present anti-pattern, with a pointer that shows it)
  minus findings the pack does not support (anti-patterns that aren't there) must be at
  least **7**. Findings that name a present anti-pattern but point at the wrong lines
  score nothing. `verify.sh` reports the counts, never which IDs are right.

**Cost** (monthly, USD), from `metrics/usage.csv`, one row per workload:

- A workload is **idle** if its `env` is not `prod` and `requests_30d` is 0. Its whole
  request is waste: `cpu_request_cores × replicas` and `mem_request_gib × replicas`.
- Otherwise its waste is what it requests beyond **p95 usage plus 20% headroom**:
  `max(0, cpu_request_cores − 1.2 × cpu_p95_cores) × replicas`, and the same for memory.
- Price per core-hour and GiB-hour comes from the row's `node_pool` in `pricing.json`,
  reduced by that pool's `committed_use_discount` (0.37 means 37% off). A month is
  `hours_per_month` hours.
- The **team** is the namespace's `platform.example.dev/team` label in
  `manifests/namespaces.yaml`. A namespace without the label, or not in the file, is
  `unallocated`.
- `waste_usd_by_team`: every team with waste (and `unallocated`), each within $1 or 1%.
  `total_waste_usd`: the sum. `idle_workloads`: exactly the idle ones, as
  `namespace/workload`.

**Debt register**: 2+ entries; `decision` is `pay-now`, `schedule` or `accept`;
`interest_hours_per_month` a number ≥ 0; `revisit_by` after 2026-10-01. At least one entry
is debt you deliberately **accept**.

## Done when

`./verify.sh` prints PASS. Your recommendations, severities and the reasons in your debt
register aren't graded; they're what you'd defend at the offsite. Write the two-minute
version in `MY-NOTES.md`.

## Rules

- No AI assistance. The tutorial, the taxonomy and the pack are all you need.
- Read the whole pack before writing a finding. For every anti-pattern you rule *out*,
  note in `MY-NOTES.md` the evidence that ruled it out.
- Don't edit `verify.sh`, `answers.sha` or `pack/`.

## Clean up

Nothing to tear down. Delete `work/` to start over.
