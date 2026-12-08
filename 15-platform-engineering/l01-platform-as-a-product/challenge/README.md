# l01 challenge: a platform roadmap the data can defend

**Type:** build to a contract (a structured roadmap, graded offline against the data).
**Time:** 2-3 hours. **Needs:** Python 3 (for `verify.sh`; your analysis can use any
language, a spreadsheet or SQLite).

## The ask

From the director of engineering:

> You've joined the platform team for our 400 services. Last quarter the team built what
> the loudest channel asked for, and the survey says developers are less happy than
> before. I want next quarter's plan on one page, from evidence: what costs us the most,
> the three things you'll do *now*, what you won't do and why, what you're retiring, and a
> paved road we can pilot with one team. Every claim should point at a row I can open.
> We're FedRAMP, so say which gates are required and which are habit.

## Setup

```bash
./setup.sh      # copies starter/roadmap.json to work/roadmap.json
```

`scenario/` holds a quarter of data (read-only):

| File | What it is |
|---|---|
| `tickets.csv` | the platform team's ticket export: `id, opened, closed, requester_team, category, toil_minutes, summary`. `toil_minutes` is the platform engineer's hands-on time. `closed` is empty while a ticket is open |
| `incidents.csv` | `id, start, end, severity, service, cause, responders, detected_by` |
| `survey.csv` | one row per respondent: team, role, a 1-5 score per area (`q_*`, 5 = happy), `willing_to_pilot` |
| `catalog.json` | the service catalog: 400 services with `team`, `golden_path`, `lead_time_p50_hours` (median commit-to-production time over 30 days) and more |
| `pain-areas.json` | the taxonomy: which ticket categories, incident causes and survey question belong to each pain area |
| `compliance.json` | the FedRAMP controls your gates may cite |

Write any analysis you like in `work/` (it is not graded). The graded artefact is
`work/roadmap.json`.

## The rules for the numbers

The director agreed these definitions with finance; use them exactly.

- **The quarter** is 2026-07-01T00:00:00Z up to, not including, 2026-10-01T00:00:00Z. A
  ticket belongs to the quarter if it was **opened** in it; an incident if it **started**
  in it.
- The export contains **duplicate rows**: the same ticket `id` more than once. Count each
  ticket once.
- **Hours lost per quarter** for a pain area is the sum of:
  - for each of its tickets: `toil_minutes / 60` plus `0.25 ×` the hours from `opened` to
    `closed` (a waiting requester loses about a quarter of their time). A ticket still open
    is measured to 2026-10-01T00:00:00Z.
  - for each of its incidents: the hours from `start` to `end` `× responders`.
- A team's **lead time** is the median of `lead_time_p50_hours` over its services.
- **Golden-path adoption** is the fraction (0 to 1) of catalog services with
  `golden_path: true`.
- A **survey score** for a pain area is the mean of its question over all respondents.

## Contract: `work/roadmap.json`

The starter shows the shape. Every field below is required.

| Field | Rule |
|---|---|
| `vision` | a sentence (20+ characters) |
| `users` | 2+ entries `{persona, needs}` |
| `problems` | **every** pain area once, as `{pain_area, hours_lost_per_quarter}`, in descending order of hours; each value within 2% of the data |
| `roadmap` | items `{id, title, horizon, pain_area, kind, interaction_mode, evidence, success_metric}` (below) |
| `not_doing` | 1+ entries `{request, reason, evidence}`, evidence as below |
| `deprecations` | 1+ entries `{what, replacement, announce, remove}`; dates `YYYY-MM-DD`, announce on or after 2026-10-01, remove at least 90 days after announce |
| `paved_road` | below |

**Roadmap items**

- `horizon`: `now`, `next` or `later`. **Exactly three** items are `now`, and they address
  the three pain areas with the most hours lost.
- The pain area with the **worst survey score** is on the roadmap somewhere.
- `kind`: `golden-path`, `guardrail`, `gate`, `enablement` or `deprecation`.
- `interaction_mode`: `x-as-a-service`, `collaboration` or `facilitation` (Team Topologies).
- `evidence`: 3+ references of the form `<file>#<key>`: `tickets.csv#<id>`,
  `incidents.csv#<id>`, `survey.csv#<question>`, `catalog.json#<service>`,
  `compliance.json#<control>`. Tickets and incidents must be in the quarter. A ticket,
  incident or survey question must belong to the item's own pain area, and at least two
  references must be of that kind. A `now` item cites at least two different files.
- `success_metric`: `{name, baseline, target}` (plus `team` for lead time). `name` is one
  of `hours_lost_per_quarter`, `ticket_count`, `survey_score`, `golden_path_adoption`,
  `lead_time_p50_hours`. The **baseline must match the data** for that item's pain area (or
  team), and the target must be an improvement.

**Paved road**

| Field | Rule |
|---|---|
| `name` | non-empty |
| `steps` | 4+ steps, from nothing to running in production |
| `pilot_teams` | 1-2 entries `{team, lead_time_p50_hours, willing_respondents}`, numbers matching the data. Each pilot team is in the **slower half** of teams by lead time **and** has **2+ respondents willing to pilot** |
| `adoption_baseline` | today's golden-path adoption |
| `guardrails` | 2+ entries `{control, kind}`, kind `preventive` or `detective` |
| `gates` | a list (it may be short); every gate `{control, compliance_ref}` cites the control that requires it, `compliance.json#<id>` |
| `escape_hatch` | how a team leaves the road, and what it must still do |
| `platform_owns`, `team_owns` | non-empty lists: the ownership split |

## Done when

`./verify.sh` prints PASS. It recomputes every number from `scenario/` with the rules
above and lists everything that doesn't match. No prose is graded; your titles, vision and
reasons are for the director, and for your notes.

## Rules

- No AI assistance. Use the tutorial, the further reading and your own scripts.
- Write your analysis as a script you could rerun next quarter, not as one-off shell
  history.
- Before you look at hours, write down in `MY-NOTES.md` what you *expect* the top three
  to be from reading the ticket counts. Compare afterwards.
- Don't edit `verify.sh` or `scenario/`.

## Clean up

Nothing to tear down. Delete `work/` to start over.
