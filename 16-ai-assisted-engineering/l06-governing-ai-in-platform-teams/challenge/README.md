# l06 challenge: does AI-assisted change hurt, and where?

**Type:** build to a contract, then decide. **Time:** 3-4 hours. **Needs:** Go 1.25+.
Offline, no model involved.

A quarter after coding agents were rolled out to every team, the engineering director
has two dashboards that disagree. One says AI-assisted pull requests fail in production
almost three times as often as the rest and wants agents switched off. The other says
adoption is at 47% and climbing and wants a bigger licence budget. Security has also
noticed agent-assisted changes in code that policy says agents must never touch.

The platform team owns the governance policy. You have the quarter's pull requests,
deploys and incidents. Build the analysis the policy will be based on, with the
classification rules below, then write the recommendation, citing the numbers that
justify it.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go run . -data data    # the stub says "not implemented"
```

`work/` is a module, `example.com/govreport`: a stub `main.go` with the input record
types, `data/` (the quarter), and `recommendation.json`, a template. It must stay a
`main` package at the module root. Standard library only.

## Input: `-data DIR`

| File | Contents |
|---|---|
| `prs.json` | array of pull requests: `id`, `team`, `author`, `labels`, `trailers` (commit trailers as `"Key: value"` strings), `opened`, `approved` (or null), `merged` (or null), `paths`, `lines_changed`, `ai_cost_usd` (agent spend recorded by the harness for that change), `reverts` (the ID of the PR it reverts, or 0) |
| `deploys.json` | array: `id`, `service`, `at`, `prs` (IDs shipped), `rollback_of` (the deploy it rolls back, or `""`) |
| `incidents.json` | array: `id`, `severity` (`sev1`-`sev4`), `caused_by_deploy`, `caused_by_pr` (0 if the postmortem didn't name one PR) |
| `risk-tiers.json` | `{"supervised": [path prefixes], "prohibited": [path prefixes]}` |

Times are RFC 3339. `govreport` exits `2` with a message on stderr if `-data` is
missing or any of the four files can't be read or parsed; otherwise it prints the report
to stdout as one JSON object and exits `0`.

## Classification rules

Apply these exactly. Each one is a decision someone made about how to count; you'll
write about them in `MY-NOTES.md`.

1. **Bots are out.** A PR whose `author` ends in `[bot]` is excluded from everything:
   metrics, violations, cost. Count them in `excluded.bot`.
2. **AI-assisted** means any of: a label `ai-assisted` (any case); a trailer whose key is
   `Assisted-by` (any case); or `ai_cost_usd > 0`. Everything else is **human**.
3. **Tier.** A PR's tier is `prohibited` if any path starts with a prohibited prefix,
   else `supervised` if any path starts with a supervised prefix, else `free`.
4. **Population.** The metrics cover merged, non-bot PRs. Non-bot PRs that weren't merged
   are counted in `excluded.unmerged` (they still count for violations and cost).
5. **Deployed.** A merged PR is deployed if it appears in the `prs` of a deploy that is
   not itself a rollback (`rollback_of` is `""`). Its **first deploy** is the one with the
   earliest `at` (the file isn't in time order).
6. **Failed.** A deployed PR failed if its first deploy D was rolled back (some deploy has
   `rollback_of` = D), or an incident on D with severity `sev1`, `sev2` or `sev3` has
   `caused_by_pr` equal to 0 or to this PR's ID. An incident that names a different PR
   doesn't fail this one; `sev4` incidents never count.
7. **Reworked.** A merged PR X is reworked if another PR Y in the population was merged
   after X and either `Y.reverts` is X's ID (at any time), or Y has the label `fix` (any
   case), shares at least one path with X, and was merged no more than 14 days
   (14 × 24 hours) after X.
8. **Review hours** is `approved - opened` in hours, for PRs in the population with an
   `approved` time.

## Output

```json
{
  "segments": {
    "all":             {"ai": {...}, "human": {...}},
    "tier:free":       {"ai": {...}, "human": {...}},
    "tier:supervised": {"ai": {...}, "human": {...}},
    "tier:prohibited": {"ai": {...}, "human": {...}}
  },
  "prohibited_ai_prs": [221, 222],
  "ai_cost_per_accepted_change": 9.01,
  "excluded": {"bot": 8, "unmerged": 7}
}
```

Each cohort object, over the PRs in the population for that segment and cohort:

| Field | Value |
|---|---|
| `prs` | how many |
| `deployed`, `failed`, `reworked` | how many of them (rules 5-7) |
| `change_failure_rate` | `failed / deployed`, or `null` when nothing was deployed |
| `review_hours_median` | the median of their review hours (the mean of the middle two for an even count), or `null` when there are none |
| `rework_rate` | `reworked / prs`, or `null` when `prs` is 0 |

- `prohibited_ai_prs`: IDs, ascending, of non-bot AI-assisted PRs in the prohibited tier,
  **merged or not**: an attempt is a policy violation too.
- `ai_cost_per_accepted_change`: the total `ai_cost_usd` of all non-bot AI-assisted PRs
  (merged or not: abandoned work costs money too), divided by the number of **accepted**
  AI-assisted changes (in the population, deployed, not failed, not reworked). `null` if
  there are none.

Don't round: the grader allows a small tolerance.

## The recommendation: `work/recommendation.json`

Run your report on `data/`, read it, then replace the template:

| Field | Contents |
|---|---|
| `decisions` | for each of `tier:free`, `tier:supervised`, `tier:prohibited`: `expand`, `continue`, `restrict` or `prohibit` agent use in that tier |
| `evidence` | at least three `{"segment", "cohort", "metric", "value"}` items, the numbers your decisions rest on, with `metric` one of `change_failure_rate`, `review_hours_median`, `rework_rate` and `value` as your report gives it (to at least 3 decimal places) |
| `violations` | the PR IDs that broke the prohibited-tier policy |
| `review_policy` | the review rule you propose for AI-assisted changes, per tier |
| `measures` | the metric names the team will track from now on (snake_case) |
| `cost_control` | how spend is budgeted and watched |
| `data_boundary` | what code and data may be sent to which model endpoints |
| `revisit_after` | the date (`YYYY-MM-DD`) the policy is reviewed again |

The decisions must follow from the evidence and the tier policy, and the evidence must
include the comparison that decides the supervised tier. Measures must be outcomes, not
activity. Text fields need a real statement (at least 40 characters).

## Done when

```bash
cd ..
./verify.sh       # exit 0 = PASS, a few seconds
```

`verify.sh` builds `work/`, checks gofmt and vet, runs your binary on two hidden datasets
(a small one where every rule above changes a number, and a generated one with an empty
cohort) and on the starter's data, compares every number within a small tolerance,
checks the usage errors, and then checks `recommendation.json` against the true numbers
for the starter's data.

## Rules

- No AI assistance. The tutorial, module 15's
  [l03](../../../15-platform-engineering/l03-measuring-platforms/), `go doc time` and
  `go doc encoding/json` are your references.
- Before you look at the numbers, write in `MY-NOTES.md` what result would make you
  restrict agents in a tier, and what would make you expand. Then look.
- Don't edit `verify.sh`, `starter/` or `data/`.
