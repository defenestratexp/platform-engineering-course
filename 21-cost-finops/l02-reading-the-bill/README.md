# l02 Reading the bill: the billing export, credits, and "what changed this month?"

By the end you can explain what one row of the Cloud Billing export means, tell list, gross
and net cost apart, find which credits a row received and why they changed, and write the
queries that answer "why is this month's bill higher?" with a service, a cause and an owner.

## Why it matters on a platform team

"The bill went up" arrives as a single number. Behind it are hundreds of thousands of rows
a day: every SKU, every project, every hour, with discounts attached in places you didn't
choose. The person who can turn that into "Cloud SQL in orders-prod, a replica nobody
removed after the failover test, about $9k" in an hour is the person the organisation trusts with
cost. On a mostly-GCP platform that means reading the BigQuery billing export fluently,
including the parts that trip people up: credits, commitments, and months of different
lengths.

## Concepts

### Three views of the same money

| View | What it is | Good for |
|---|---|---|
| **The invoice** | a monthly PDF for accounts payable | paying the bill. Too coarse and too late for analysis |
| **Cloud Billing reports** (console) | charts and tables over the billing data, filterable by project, service, SKU, label | quick questions, a cross-check on your own numbers |
| **The billing export to BigQuery** | every line item, loaded into a dataset you own, several times a day | everything else: allocation, trends, anomalies, joins with business data |

Turn the export on for every billing account on day one: it is not fully retroactive, and
history you didn't export is history you can't query later (check the current docs for
what, if anything, gets backfilled). There are three export types:

- **Standard usage cost** (`gcp_billing_export_v1_<billing account id>`): one row per SKU,
  project, label set and usage period. Enough for most questions.
- **Detailed usage cost** (`gcp_billing_export_resource_v1_<billing account id>`): adds
  resource-level fields (which VM, which disk) and is where GKE cost allocation data
  (namespace and Kubernetes labels) shows up. Bigger, and what you want for allocation (l03).
- **Pricing** (`cloud_pricing_export`): the list and contract prices per SKU, so you can
  explain a rate.

### Anatomy of a row

Each row says: *this much of this SKU was used in this project, in this place, during this
period, and cost this much, with these credits applied*. The fields that matter most (the
export has more; nested fields are written `parent.child`):

| Field | Meaning |
|---|---|
| `service.description` | the product: Compute Engine, Cloud Logging, BigQuery ... |
| `sku.description`, `sku.id` | the exact thing priced: "N2 Instance Core running in Americas", "Log Volume" |
| `usage_start_time`, `usage_end_time` | the usage period (hourly in the real export) |
| `project.id`, `project.labels`, `project.ancestors` | the project, its labels, and its folders up to the organisation |
| `labels` | labels on the resource itself (VM, disk, bucket, GKE-propagated labels) |
| `location.region` | where it ran |
| `usage.amount`, `usage.unit`; `usage.amount_in_pricing_units`, `usage.pricing_unit` | how much, in raw units (seconds, bytes) and in the units it is priced in (hours, GiB) |
| `cost` | the charge **before** credits, at your price (list, or your contract price) |
| `credits` | a **repeated** field: zero or more `{name, amount, type, id, full_name}` entries; amounts are **negative** |
| `invoice.month` | `YYYYMM`: the invoice this row lands on |
| `cost_type` | `regular`, `tax`, `adjustment`, `rounding_error` |
| `export_time` | when the row was written; rows for a period keep arriving and being revised for a while |

Recent exports also carry fields such as `cost_at_list` (what it would have cost at list
price) and resource manager `tags`; check the current schema reference before relying on a
field.

### List, gross, net

- **List cost**: the published price times usage.
- **Gross cost** (`SUM(cost)`): what you were charged before credits. With a negotiated
  contract this is already below list.
- **Net cost** (`SUM(cost) + SUM(credits.amount)`): what you actually pay. This is the number
  teams should see, and the one you explain changes in.

The classic mistake is to explain a change in gross cost. A row's gross cost can stay flat
while its net cost jumps, because a credit stopped; or gross can jump while net stays flat,
because a promotion covers the increase.

### Credits: where the discounts live

The `type` of a credit tells you which mechanism produced it:

| `credits.type` | Produced by |
|---|---|
| `COMMITTED_USAGE_DISCOUNT` | a resource-based committed use discount covering this usage |
| `COMMITTED_USAGE_DISCOUNT_DOLLAR_BASE` | a spend-based committed use discount |
| `SUSTAINED_USAGE_DISCOUNT` | the automatic discount for running eligible machine types most of the month |
| `DISCOUNT` | contractual discounts |
| `PROMOTION` | promotional and trial credits, migration credits |
| `FREE_TIER` | the free usage allowance of a service |
| `SUBSCRIPTION_BENEFIT` | subscription-based programmes |

How a **resource-based CUD** shows up is worth knowing exactly, because it explains many
"the bill went up and nothing changed" tickets:

1. The commitment itself is billed as its own SKU ("Commitment v1: N2 Cpu in Americas for
   1 Year"), in the project that bought it, every day, whether or not anything uses it. That
   charge is the discounted price of the committed vCPUs and memory.
2. Matching usage rows (the N2 cores and RAM actually running) are charged at the normal
   price in `cost`, and receive a `COMMITTED_USAGE_DISCOUNT` credit that cancels the covered
   part. With CUD sharing on, the credits can land in other projects on the billing account.
3. Net effect: covered usage costs the commitment price instead of the on-demand price.

When a commitment **expires**, step 1 stops (gross falls) and step 2 stops (credits vanish),
so **gross goes down while net goes up**. Spend-based commitments have been moving to a new
billing model that changes how they appear in the export; read the current docs for how
yours are represented before you write queries that depend on it.

### Invoice month, usage time, and the length of a month

- Group by `invoice.month` to match the invoice. Late-arriving usage and corrections can land
  on a later invoice than the usage period suggests.
- **A month is not a month.** October has 31 days, November 30, February 28. A service that
  costs exactly the same per day costs 3% less in November. Compare **per day** (or per
  hour) when you ask "did anything change?", and only use monthly totals when you're talking
  about the invoice.
- **The last day or two is incomplete.** Usage keeps arriving after the fact. A trend chart
  that ends today will show a fake drop at the right edge; cut off the last couple of days
  or label the data freshness.

### Querying the export

In BigQuery, `credits` and `labels` are arrays of structs. You expand them with `UNNEST`,
always inside a subquery or a `LEFT JOIN`, so rows **without** credits aren't dropped:

```sql
-- BigQuery: net cost per service per invoice month
SELECT
  invoice.month,
  service.description AS service,
  SUM(cost) AS gross,
  SUM(IFNULL((SELECT SUM(c.amount) FROM UNNEST(credits) AS c), 0)) AS credits,
  SUM(cost) + SUM(IFNULL((SELECT SUM(c.amount) FROM UNNEST(credits) AS c), 0)) AS net
FROM `billing_ds.gcp_billing_export_v1_XXXXXX_XXXXXX_XXXXXX`
WHERE invoice.month IN ('202610', '202611')
GROUP BY 1, 2
ORDER BY 2, 1;
```

A label lookup is the same shape: `(SELECT value FROM UNNEST(labels) WHERE key = 'team')`.
Two cost habits for BigQuery itself: filter on the partition column (the export is
partitioned by usage or export time; check yours) and select only the columns you need,
because you pay for bytes scanned.

The challenge gives you the same data in SQLite, so you can practise offline. The mapping:

| BigQuery | SQLite (3.38+) |
|---|---|
| `service.description` | `service ->> 'description'` |
| `UNNEST(credits) AS c`, `c.amount` | `json_each(credits) AS c`, `c.value ->> 'amount'` |
| `IFNULL(x, 0)` | `COALESCE(x, 0)` (or `IFNULL`) |

### A method for "what changed?"

1. **Is it real?** Compare net, per day, for complete periods. Check the change survives
   normalisation for days in the month.
2. **Where?** Rank services by the change in **net** cost. Then, inside the top services,
   rank by SKU and by project.
3. **Usage or rate?** Decompose the change. If `usage.amount` moved, usage changed. If usage
   is flat but credits or the price per unit changed, the rate changed: a commitment lapsed,
   a promotion ended, a free tier ran out, a price moved.
4. **Whose?** Usage changes belong to the team that owns the resources (resource label, else
   project label, else the project's folder). Rate changes belong to whoever owns the
   discount, usually the central team that bought the commitment.
5. **What's left?** Check what you can't attribute at all (no labels, no project) and say how
   big it is.

Write the answer as: *service, cause, owner, amount*. "Cloud SQL, usage, orders, +$9k"
can be acted on. "Databases are up" can't.

## Try it

From `challenge/`, after `./setup.sh`:

```bash
sqlite3 work/bill.db '.schema billing'
sqlite3 -header -column work/bill.db "
  SELECT service ->> 'description' AS service, sku ->> 'description' AS sku, cost, credits
  FROM billing WHERE sku ->> 'description' LIKE 'N2 Instance Core%' LIMIT 3"
```

The `credits` column is a JSON array. Expand it:

```bash
sqlite3 -header -column work/bill.db "
  SELECT invoice ->> 'month' AS month, c.value ->> 'type' AS type,
         ROUND(SUM(c.value ->> 'amount'), 2) AS amount
  FROM billing, json_each(billing.credits) AS c
  GROUP BY 1, 2 ORDER BY 1, 2"
```

Note what that join does to rows with an empty `credits` array: they produce no output
rows. Fine for summing credits, wrong if you also sum `cost` in the same query. Gross cost
by service, which does not need the join:

```bash
sqlite3 -header -column work/bill.db "
  SELECT service ->> 'description' AS service,
         ROUND(SUM(CASE WHEN invoice ->> 'month' = '202610' THEN cost END), 2) AS oct,
         ROUND(SUM(CASE WHEN invoice ->> 'month' = '202611' THEN cost END), 2) AS nov
  FROM billing GROUP BY 1 ORDER BY 1"
```

That's gross. Before believing anything it tells you, read the next section.

## Common mistakes

- **Explaining gross instead of net.** A lapsed commitment makes gross fall and net rise;
  a promotion makes gross rise and net stay put.
- **Inner-joining the credits array** and summing `cost` in the same query: rows without
  credits disappear, and rows with two credits are counted twice.
- **Forgetting the sign.** Credit amounts are negative; net is `cost + credits`, not
  `cost - credits`.
- **Comparing months of different lengths** without normalising per day.
- **Reading the last two days** as a real drop.
- **Treating the commitment fee as waste.** It is the price of the discount; judge it by
  utilisation (l04).
- **Ignoring `cost_type`.** Tax and adjustment rows are part of what you pay; leave them out
  only on purpose, and say so.
- **Pinning queries to a schema** without checks. Google adds fields and changes how some
  discounts are represented; queries that silently return zero are worse than ones that
  fail.

## AWS ↔ GCP

| Concern | GCP | AWS |
|---|---|---|
| Line-item data | Cloud Billing export to BigQuery (standard, detailed, pricing) | Cost and Usage Report, now CUR 2.0 through Data Exports, delivered to S3 as Parquet |
| Query engine | BigQuery | Athena (with a Glue table), or load into Redshift |
| Discounts in the data | `credits` array on each row, by `type`; commitment fee SKUs | separate columns: `reservation_*`, `savings_plan_*`, plus line item types such as `SavingsPlanCoveredUsage`, `SavingsPlanNegation`, `DiscountedUsage`, `RIFee` |
| "Net" cost | `cost + SUM(credits.amount)` | the net or amortized cost columns (`line_item_net_unblended_cost`, `savings_plan_savings_plan_effective_cost`, ...) |
| Allocation metadata | project, folders (`project.ancestors`), labels | account, cost categories, activated cost allocation tags |
| Automatic discount for steady use | sustained use discounts (some machine types) | none |
| Console reports | Cloud Billing reports | Cost Explorer |

The AWS terms worth knowing for interviews: **unblended** (the rate each line was actually
charged), **blended** (an average across an organisation, for invoice reconciliation only),
and **amortized** (upfront commitment fees spread over the hours they cover).

## Check yourself

1. A row has `cost` 120.00 and two credits of -40.00 (committed use) and -8.00 (sustained
   use). What are its gross and net cost?
2. Net Compute Engine cost rose $8k this month while gross fell $14k. Give the most likely
   explanation and say which rows you'd look at to confirm it.
3. Why should a `UNNEST(credits)` (or `json_each`) be inside a subquery when you also sum
   `cost`?
4. A service cost $3,100 in October and $3,000 in November. Did anything change?
5. The mobile team's Cloud Run gross cost doubled but its net cost didn't move. What would you check,
   and what should you tell the analytics team?
6. Which team owns the fix for a lapsed commitment, and why not the teams whose usage lost
   the discount?

<details>
<summary>Answers</summary>

1. Gross 120.00; net 120.00 - 40.00 - 8.00 = 72.00.
2. A resource-based commitment expired: its fee SKU disappeared (gross down), and the
   `COMMITTED_USAGE_DISCOUNT` credits on the covered usage disappeared (net up). Look for
   "Commitment v1" SKU rows in the old month and none in the new, and for that credit type
   in the old month only.
3. Joining each row to its credits multiplies rows with several credits and drops rows with
   none, so `SUM(cost)` over the join is wrong. Sum the credits per row in a subquery and
   keep one row per line item.
4. No: $100 a day both months. October has 31 days, November 30.
5. Check `credits` for a `PROMOTION` (or other) credit and when it ends. Tell the mobile team
   the usage really doubled, it is free only until the credit runs out, and to plan for the net
   cost appearing then.
6. The central team that owns the commitment portfolio: buying and renewing commitments is
   a rate decision made against the whole estate. The teams' usage didn't change; their
   price did.

</details>

## Further reading

- *Cloud FinOps*, 2nd ed. (Storment, Fuller): ch 5 (anatomy of the bill, spend = usage ×
  rate, "a month is not a month"), ch 8 (reporting as a product, data lag, report quality),
  ch 10 (the inform phase, anomalies hidden in totals), ch 16 (rate levers and how
  discounts land).
- *Mastering Elastic Kubernetes Service on AWS*, 2nd ed. (Orr): ch 26 (querying CUR with
  Athena, keeping scans cheap).
- Cloud Billing export to BigQuery: <https://cloud.google.com/billing/docs/how-to/export-data-bigquery>
- Standard usage cost data schema: <https://cloud.google.com/billing/docs/how-to/export-data-bigquery-tables/standard-usage>
- Example queries for the export: <https://cloud.google.com/billing/docs/how-to/bq-examples>
- Committed use discounts in the billing data:
  <https://cloud.google.com/compute/docs/instances/committed-use-discounts-overview>
- AWS Data Exports (CUR 2.0): <https://docs.aws.amazon.com/cur/latest/userguide/what-is-data-exports.html>
