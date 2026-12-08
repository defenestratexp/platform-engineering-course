# l03 challenge: DORA metrics from raw events

**Type:** build to a contract (a program, graded on eight event sets). **Time:** 2-3 hours.
**Needs:** Python 3 (the starter and `verify.sh`), or Go 1.25+ if you write it in Go.

## The ask

From the platform product manager:

> Every team quotes DORA numbers from a different dashboard, and none of them agree. I
> want one calculator, fed from the raw events our deploy system, Git and the incident
> tool already export, with definitions written down so nobody can argue about them. The
> numbers will go in the quarterly review, so the edge cases matter: rollbacks, hotfixes,
> the same commit in two deploys, events in five time zones, and the log shipper that
> sends everything twice.

## Setup

```bash
./setup.sh                                    # copies starter/dora to work/dora
work/dora sample $(cat sample/args)           # run it on the worked example
work/dora sample $(cat sample/args) | diff - sample/expected.json
```

## Input

`dora <events-dir> <start> <end>`: dates `YYYY-MM-DD`. The **window** is from `start`
00:00 UTC up to, not including, `end` 00:00 UTC. `<events-dir>` holds three files, one
JSON object per line. Blank or whitespace-only lines are ignored. The shipper sometimes
sends a line twice: **two objects with the same `id` (commits: `sha`) are one event**;
keep the first.

| File | Fields |
|---|---|
| `commits.jsonl` | `sha`, `service`, `time` |
| `deploys.jsonl` | `id`, `service`, `env` (`prod` or `staging`), `time`, `status` (`succeeded` or `failed`), `kind` (`normal`, `hotfix` or `rollback`), `commits` (list of shas), `rollback_of` (a deploy id, only on rollbacks) |
| `incidents.jsonl` | `id`, `service`, `opened`, `resolved` (`null` while open), `severity`, `caused_by` (a deploy id or `null`) |

Every timestamp is ISO 8601 with a zone: `Z` or an offset such as `-07:00` or `+05:30`.
Compare instants, not strings.

## Definitions

Only `env: prod` deploys count anywhere. Staging is ignored entirely (except that its
service still appears in the report).

- **Change deploys** of a service: its prod deploys with `status: succeeded`, `kind`
  `normal` or `hotfix`, and `time` in the window.
- **`deployments`**: the number of change deploys. **`deploys_per_week`**:
  `deployments / days × 7`, where `days` is the window length.
- **`lead_time_hours_p50`**: for each commit, find its **first** succeeded prod deploy that
  is not a rollback and lists it (over all time, not just the window). If that deploy is
  in the window and the commit is in `commits.jsonl`, the commit's lead time is the hours
  from the commit's `time` to that deploy's `time`, or `0` if the commit's time is later
  (clock skew). The metric is the median over those commits. A commit whose first such
  deploy was before the window is not counted, even if it is deployed again inside it.
- **`change_failure_rate`**: the fraction of change deploys that **failed in production**:
  some prod deploy with `kind: rollback` names it in `rollback_of` (whatever the
  rollback's status, and whenever it happened), **or** some incident names it in
  `caused_by`. A deploy that is both counts once.
- **`time_to_restore_hours_p50`**: the median, over incidents whose `opened` is in the
  window and that have a `resolved` time, of the hours from `opened` to `resolved`.
  Incidents count for the service named in the incident.
- **`rework_rate`**: (change deploys with `kind: hotfix` + succeeded prod rollbacks in the
  window) ÷ (change deploys + succeeded prod rollbacks in the window). This is the
  share of deploys that were unplanned work.
- A **median** of an even number of values is the mean of the middle two. A metric with
  nothing to measure is `null`. `deployments` is always an integer and `deploys_per_week` a
  number (so `0` and `0.0` when nothing shipped).

## Output

One JSON object on stdout; key order and whitespace don't matter:

```json
{
  "window":   {"start": "2026-10-01", "end": "2026-10-15", "days": 14},
  "services": {"<service>": {<metrics>}, ...},
  "overall":  {<metrics>}
}
```

`<metrics>` is the six keys above. `services` has every service named anywhere in the
three files (any env, any time). `overall` computes the same definitions over all
services' events pooled together (a median of all lead times, not a median of service
medians). Numbers may be unrounded: hours and per-week figures must be within 0.01 of the
expected value, rates within 0.001.

## Worked example

`sample/` (window 2026-10-01 to 2026-10-15, 14 days):

- `checkout`: deploy `d1` ships commits from 24 h and 18 h earlier; `d2` ships one from
  24 h earlier and is rolled back an hour later (`d3`), and incident `i1`, caused by `d2`,
  lasts 45 minutes. So 2 deployments (1.0 a week), lead times 24, 18, 24 (median 24),
  change failure rate 1/2, time to restore 0.75 h, rework rate (0 hotfixes + 1 rollback) /
  (2 + 1).
- `search`: one staging deploy (ignored) and one prod deploy 28 h after its commit.
- `overall`: 3 deployments, lead times 24, 18, 24, 28 (median 24), and so on.

The full expected output is `sample/expected.json`.

## Done when

`./verify.sh` prints PASS. It runs your program on `sample/` and on the seven event sets
in `cases/`, each built around particular edge cases (the failure message names them),
and compares every metric for every service and overall. You may read the case inputs;
don't read `cases/expected.dat`.

## Rules

- No AI assistance. The tutorial and the DORA guides are your references.
- Before writing code, compute the sample by hand and check it against
  `sample/expected.json`. Write down any definition you had to read twice.
- In `MY-NOTES.md`, for each metric, write how a team could make it look better without
  delivering better. That is the part of this lesson that matters in a review.
- Don't edit `verify.sh`, `sample/` or `cases/`.

## Clean up

Nothing to tear down. Delete `work/` to start over.
