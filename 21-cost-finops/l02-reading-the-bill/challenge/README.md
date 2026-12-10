# l02 challenge: explain the November bill

**Type:** investigation, graded offline. **Time:** 1.5-2.5 hours.
**Needs:** Python 3 with SQLite 3.38+ (for `setup.sh` and `verify.sh`); the `sqlite3`
command-line tool is convenient but optional. Use SQL, Python or `jq`, whatever you like.

## The ticket

From finance, copied to the platform team:

> The November invoice for the shop's billing account is about 20% higher than October's.
> Leadership meets on Friday. We need: the totals both months, gross and net, so we can
> reconcile with the invoice; which discounts and credits we received each month; the two
> things that explain the increase, what kind of change each one is, and which team owns
> fixing it; and how much of November we can't attribute to any team at all. Please don't
> send us a chart of gross cost by service. Last time that sent three teams chasing the
> wrong thing.

## Setup

```bash
./setup.sh                  # builds work/bill.db and copies starter/answers.json
sqlite3 work/bill.db        # table `export` (one JSON document per row), view `billing`
```

`data/billing_export.jsonl` is a synthetic Cloud Billing export for one billing account,
October and November 2026, one JSON row per line, with the field names and nesting of the
BigQuery **standard usage cost** export. To keep it small, rows are **daily** instead of
hourly. Prices are illustrative. `tools/load.py` explains the `billing` view.

## Contract: `work/answers.json`

```json
{
  "months": {
    "2026-10": {"gross": 0.0, "credits": 0.0, "net": 0.0},
    "2026-11": {"gross": 0.0, "credits": 0.0, "net": 0.0}
  },
  "net_change_pct": 0.0,
  "net_per_day_change_pct": 0.0,
  "credits_by_type": {"2026-10": {"<TYPE>": 0.0}, "2026-11": {"<TYPE>": 0.0}},
  "causes": [
    {"service": "<service.description>", "kind": "usage", "team": "<team>", "net_change_usd": 0.0},
    {"service": "<service.description>", "kind": "rate",  "team": "<team>", "net_change_usd": 0.0}
  ],
  "unattributed_net_2026_11": 0.0
}
```

Definitions:

- A row belongs to the month in its `invoice.month`. Include **every** row, whatever its
  `cost_type`.
- **gross** = sum of `cost`; **credits** = sum of every credit `amount` (a negative number);
  **net** = gross + credits.
- **net_change_pct**: November net vs October net, as a percentage (`12.5` = +12.5%).
  **net_per_day_change_pct**: the same, comparing net cost per day of each month.
- **credits_by_type**: for each month, the sum of credit amounts per `credits.type`, listing
  exactly the types that occur that month.
- **causes**: the **two services** (by `service.description`) whose net cost rose the most
  from October to November, in either order. For each:
  - `kind`: `usage` if it is mainly the quantity used that changed, `rate` if it is mainly
    the price paid for that usage (discounts gained or lost, fees);
  - `team`: who owns the fix. For a usage change, the team whose resources used more. For a
    rate change, the team that owns the discount or commitment that changed (the team of
    the project it is billed in). A row's team is its resource label `team` if it has one,
    otherwise its project's label `team`.
  - `net_change_usd`: that service's November net minus its October net, across the whole
    billing account.
- **unattributed_net_2026_11**: November net cost of rows with no `team` label on the
  resource or on its project (rows with no project included).

Money within $1 (0.05% for large totals), percentages within 0.1 points.

## Done when

`./verify.sh` prints PASS. It tells you which fields are wrong, but for the causes only
how many of your two services are right.

## Rules

- No AI assistance. The tutorial, the data and the BigQuery export docs are your references.
- Write every query you used in `MY-NOTES.md`, as you would attach them to the reply to
  finance so someone can rerun them next month.
- Before you look at net cost, write down what a gross-cost-by-service chart would have told
  leadership. Then compare.
- Don't edit `verify.sh`, `answers.dat`, `tools/` or `data/`.

## Clean up

Nothing to tear down. Delete `work/` to start over (`./setup.sh` rebuilds the database).
