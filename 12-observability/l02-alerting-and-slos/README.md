# l02 Alerting and SLOs: page on what users feel, and only when it matters

By the end you can define an SLI and SLO for a service, turn the SLO into an error budget,
write multi-window, multi-burn-rate alerts that page fast for real outages and stay quiet
for blips, and configure Alertmanager routing, grouping, inhibition and silences so each
alert reaches the right people once.

## Why it matters on a platform team

Alerts are how a platform wakes people up, and every bad page costs sleep, trust and
attention. Teams with hundreds of alerts on CPU, single pod restarts and disk at 70% learn
to ignore the pager, and then miss the one page that mattered. Platform teams usually own
the alerting pipeline (Prometheus rules, Alertmanager, the paging integration) and the
SLO templates every service team copies. Getting those right once fixes on-call for
everyone.

## Concepts

### Symptoms, not causes

A **symptom** is something a user experiences: requests failing, requests slow, data
missing. A **cause** is something that might produce a symptom: high CPU, a pod restart,
a full queue, a node going away.

Page on symptoms. A cause alert fires when nothing is wrong for users (CPU at 90% on a
healthy batch node) and stays silent when something is (a bug returning 500s at 5% CPU).
Causes belong on dashboards, where an engineer who is already investigating can use them,
and in low-urgency tickets when they predict trouble (a disk filling at a rate that runs out
in three days, a certificate expiring next week).

A page should pass three tests: **urgent** (it can't wait until working hours),
**important** (users are or will soon be affected), and **actionable** (a human can do
something now). Fail any of them and it becomes a ticket, a chat message, automation, or
nothing.

### SLIs, SLOs and error budgets

- An **SLI** (service level indicator) is a measurement of user experience, expressed as a
  ratio of good events to valid events: "the fraction of HTTP requests that did not return
  5xx", "the fraction of requests served in under 300 ms". A ratio between 0 and 1 is easy
  to reason about and aggregates correctly.
- An **SLO** (objective) is a target for the SLI over a window: "99.9% of requests succeed,
  measured over a rolling 30 days".
- An **SLA** (agreement) is a contract with consequences, usually looser than the SLO so
  you breach the SLO (and react) long before you breach the SLA.

The **error budget** is what the SLO allows to fail: `1 − SLO`. At 99.9% over 30 days that
is 0.1% of requests, or, if traffic were even, 43.2 minutes of total outage
(30 × 24 × 60 × 0.001). The budget turns reliability into a shared, spendable number. While
budget remains, the team ships features and takes risks. When it runs out, an **error
budget policy** (agreed in advance) shifts work towards reliability: freeze risky changes,
fix the causes of recent incidents.

Choose SLOs from what users need, not from what the system happens to deliver today, and
not 100%: every extra nine costs roughly ten times as much and users can't tell the
difference past a point (their own network is less reliable than that).

### Burn rate

The **burn rate** is how fast you are spending the budget, relative to spending it evenly
over the window:

```
burn rate = observed error ratio / (1 − SLO)
```

At a burn rate of 1, the budget lasts exactly 30 days. At 14.4, it is gone in about two
days (30 / 14.4 ≈ 2.08 days), and one hour at that rate spends 2% of the month's budget.
An error ratio of 1.44% against a 99.9% SLO is a burn rate of 14.4.

Alerting on burn rate instead of a fixed error percentage makes the threshold mean the same
thing for every SLO: "at this rate you lose X% of the budget in Y hours".

### Multi-window, multi-burn-rate alerts

Naive approaches all fail somewhere:

- **"Error ratio over 0.1% for 5 minutes"** pages for every blip that the budget could
  easily absorb. High recall, terrible precision.
- **"Burn rate over 1 across 30 days"** is accurate but notices an outage hours late and
  keeps firing for days after it ends.
- **"Burn rate over 14.4 over the last hour"** catches big outages, but keeps firing for up
  to an hour after recovery (the hour still contains the bad minutes), and never notices a
  steady slow burn.

The approach in the Google SRE workbook combines two ideas:

1. **Several burn rates**: a high one over a short window catches fast, severe outages and
   pages; a low one over a long window catches slow leaks and opens a ticket.
2. **Two windows per condition**: a long window (is this significant?) **and** a short
   window, about 1/12 of the long one (is it still happening?). The short window makes the
   alert stop soon after the problem stops, instead of an hour later.

The usual starting point for a 30-day SLO:

| Severity | Long window | Short window | Burn rate | Budget spent when it fires |
|---|---|---|---|---|
| page | 1 h | 5 m | 14.4 | 2% |
| page | 6 h | 30 m | 6 | 5% |
| ticket | 1 d | 2 h | 3 | 10% |
| ticket | 3 d | 6 h | 1 | 10% |

In PromQL, with recording rules for the error ratio over each window:

```yaml
- alert: PaymentsErrorBudgetBurn
  expr: |
    (
      service:http_requests_errors:ratio_rate1h{service="payments"} > (14.4 * 0.001)
      and
      service:http_requests_errors:ratio_rate5m{service="payments"} > (14.4 * 0.001)
    )
    or
    (
      service:http_requests_errors:ratio_rate6h{service="payments"} > (6 * 0.001)
      and
      service:http_requests_errors:ratio_rate30m{service="payments"} > (6 * 0.001)
    )
  for: 2m
  labels: {severity: page, service: payments, slo: payments-availability}
  annotations:
    summary: "payments is burning its error budget ({{ $value | humanizePercentage }} errors)"
    runbook_url: https://runbooks.example.com/payments/error-budget-burn
```

`and` keeps a series from the left only when the right has a series with the same labels;
`or` takes the union. Both sides therefore need the same labels, which is another reason to
record the ratios with `sum by (service)`. `for` makes the condition hold for that long
before the alert moves from **pending** to **firing**; keep it short here, because the
windows already provide the smoothing.

Two practical notes. Long windows need data: a 3-day ratio on a Prometheus with 2 days of
retention is a 2-day ratio. And low-traffic services make ratios jumpy (one failure in ten
requests is 10%); for those, alert on absolute counts or synthetic traffic instead, or
accept a longer window.

### Latency SLOs

A latency SLI is the same shape: good = requests faster than the threshold. With a
histogram that has a bucket at the threshold, the bad ratio is
`1 − rate(bucket{le="0.3"}) / rate(count)`, summed by service, and the same burn-rate table
applies. This is why l01 asked for the "slower than" ratio, not just a p99.

### Alertmanager

Prometheus evaluates the rules and sends firing alerts to **Alertmanager**, which decides
who is told, how, and how often. Its configuration has four parts that matter:

**The routing tree.** Every alert enters at the top `route` and walks down its children.
The first child whose `matchers` all match takes it (depth first); without `continue:
true`, matching stops there. If no child matches, the parent's receiver gets it. Order is
therefore significant: put the narrow, special cases (a dead man's switch, staging) before
the broad ones.

```yaml
route:
  receiver: team-chat                  # default when nothing below matches
  group_by: [alertname, service]
  routes:
    - matchers: ['env="staging"']      # staging never pages
      receiver: team-chat
    - matchers: ['severity="page"', 'team="payments"']
      receiver: payments-pager
      continue: true                   # also try the next sibling
    - matchers: ['severity="page"', 'team="payments"']
      receiver: payments-chat
```

Matchers use the same syntax as PromQL selectors: `=`, `!=`, `=~`, `!~`.

**Grouping.** Alerts with the same values of the `group_by` labels are batched into one
notification. An outage that fires the same alert on 40 pods becomes one page listing 40
pods, not 40 pages. Group by the labels that identify the problem (alert name, service,
cluster), not by the ones that identify its instances (pod, instance). Three timers control
the batching:

- `group_wait` (default 30s): how long to wait for more alerts before the first
  notification of a new group.
- `group_interval` (default 5m): how long to wait before notifying about **new** alerts
  added to a group that already notified.
- `repeat_interval` (default 4h): how often to re-send a notification that hasn't changed.

**Inhibition.** An inhibit rule mutes **target** alerts while a matching **source** alert
is firing, when the labels listed in `equal` are the same on both:

```yaml
inhibit_rules:
  - source_matchers: ['severity="page"']
    target_matchers: ['severity="ticket"']
    equal: [service]                   # only for the same service
```

Common uses: a page suppresses the ticket for the same SLO; "cluster unreachable"
suppresses every per-service alert in that cluster. Forgetting `equal` mutes targets
everywhere whenever any source fires.

**Silences.** A silence mutes matching alerts for a fixed time, set by a human during
planned work or while an incident is already being handled:

```bash
amtool silence add --alertmanager.url=http://localhost:9093 \
  --comment="node pool upgrade, CHG-1234" --duration=2h \
  'cluster="prod-eu-1"' 'alertname=~"Node.*"'
amtool silence query
amtool silence expire <id>
```

Always set a comment and the shortest duration that works; a forgotten week-long silence
is how a second outage goes unnoticed.

### Watching the watcher

If Prometheus or Alertmanager dies, nothing pages, and nothing pages about that either.
The standard defence is a **dead man's switch**: an alert that is always firing
(`expr: vector(1)`, conventionally `Watchdog`), routed with a short `repeat_interval` to an
external service that pages when the heartbeat **stops arriving**. Add `up == 0` and
`absent()` alerts for the targets and series your SLOs depend on, so missing data doesn't
look like perfect health.

### Alert fatigue, runbooks and on-call health

- Every page links a **runbook** (`runbook_url` annotation): what the alert means, how to
  confirm impact, the first three things to check, how to mitigate, who to escalate to.
  The `summary` says what is wrong in one line a sleepy person can read.
- Review every page weekly. For each: was it real, was it actionable, was it urgent? Delete
  or demote the ones that weren't. Measure pages per on-call shift; one or two out-of-hours
  pages a week is a common ceiling.
- Prefer one SLO alert per user journey over dozens of cause alerts per component.
- Alert on metrics, not on log text: a reworded log message silently breaks a log-based
  alert.

## Try it

You need `promtool`, `amtool` and `alertmanager` (the challenge's `setup.sh` fetches pinned
releases if they are missing).

1. Do the burn-rate arithmetic for a 99.5% SLO over 28 days: the budget in minutes, the
   error ratio that corresponds to a burn rate of 14.4, and how long the budget lasts at
   that rate.
2. Write the routing tree above to `am.yml` with receivers `team-chat`, `payments-pager`
   and `payments-chat` (each `webhook_configs: [{url: 'http://localhost:9/'}]`), then:

   ```bash
   amtool check-config am.yml
   amtool config routes show --config.file=am.yml
   amtool config routes test --config.file=am.yml severity=page team=payments
   amtool config routes test --config.file=am.yml severity=page team=payments env=staging
   ```

   Expect `payments-pager,payments-chat` and then `team-chat`. Move the staging route below
   the pager routes and test again: order matters.
3. Run a local Alertmanager and watch inhibition happen:

   ```bash
   alertmanager --config.file=am.yml --storage.path=/tmp/am --cluster.listen-address= &
   amtool --alertmanager.url=http://localhost:9093 alert add alertname=Burn severity=page service=payments
   amtool --alertmanager.url=http://localhost:9093 alert add alertname=Burn severity=ticket service=payments
   amtool --alertmanager.url=http://localhost:9093 alert query -o extended
   ```

   Add the `inhibit_rules` block above, restart, re-add both alerts, and query with
   `amtool alert query --inhibited`. Then open `http://localhost:9093`, find the groups, and
   create a silence in the UI. `kill %1` when done.

## Common mistakes

- **Paging on causes** (CPU, memory, a single restart) and on every 5xx. Make them
  dashboard panels or tickets; page on the SLO.
- **One window only.** A long window alone keeps paging for an hour after recovery; a short
  window alone pages for blips.
- **Ratios that lose labels.** `and`/`or` match on labels; if one side is `sum by (service)`
  and the other keeps `job`, the `and` matches nothing and the alert never fires, with no
  error anywhere.
- **`for` too long on a page.** A 15-minute `for` on a 14.4x burn delays the page by 15
  minutes and spends another chunk of the budget before anyone looks.
- **Routes in the wrong order,** or a missing `continue`, so an alert lands on the first
  broad route and never reaches the specific one. Test with `amtool config routes test`.
- **Grouping by instance labels,** producing one page per pod.
- **Inhibit rules without `equal`,** which mute every ticket in the company whenever any
  page fires.
- **No dead man's switch.** A crashed Alertmanager is the quietest outage there is.

## AWS ↔ GCP

| Piece | Self-run | Google Cloud | AWS |
|---|---|---|---|
| Rule evaluation | Prometheus with `PrometheusRule` | GMP managed rule evaluator (`Rules`, `ClusterRules`, `GlobalRules`); or Cloud Monitoring alerting policies written in PromQL | Amazon Managed Service for Prometheus rule groups; CloudWatch alarms |
| Alert routing | Alertmanager | GMP can run a managed Alertmanager, configured from a Secret named `alertmanager` in the `gmp-public` namespace; or Cloud Monitoring notification channels | AMP's alert manager (Alertmanager config, SNS receivers) |
| SLOs | rules you write (or generators such as Sloth or Pyrra) | Cloud Monitoring **services and SLOs**, with burn-rate alerting policies built in (`select_slo_burn_rate`) and the error budget charted for you | CloudWatch Application Signals SLOs |

What differs on GCP: Cloud Monitoring SLOs are defined per service and computed by Google,
including the budget and burn-rate charts; you choose the lookback windows and thresholds
in the alerting policy, and it is common to configure the same two-window pattern by
creating two policies. GMP rules are plain Prometheus rules, so the YAML in this lesson
carries over; only the wrapper CRD changes. Paging still usually goes through a
PagerDuty-style service from either path.

## Check yourself

1. Your SLO is 99.95% over 30 days. How many minutes of total outage is the budget, and
   what error ratio is a burn rate of 6?
2. Why does the fast-burn page pair a 1-hour window with a 5-minute window, rather than
   using either alone?
3. A 3-minute deploy blip produces 10% errors. Does the 14.4x / 1h-5m condition fire for a
   99.9% SLO? Show the rough arithmetic.
4. You get 40 notifications for one outage, one per pod. Which Alertmanager setting do you
   change, and to what?
5. A page and a ticket fire for the same SLO. How do you make on-call receive only the page,
   without hiding tickets for other services?
6. What is a dead man's switch, and why can't Prometheus alert on its own death?

<details>
<summary>Answers</summary>

1. 30 × 24 × 60 × 0.0005 = 21.6 minutes. Burn rate 6 is an error ratio of 6 × 0.0005 =
   0.3%.
2. The long window decides whether enough budget has been spent to matter (no paging for
   blips); the short window confirms it is still happening, so the alert resolves within
   minutes of recovery instead of staying on for most of an hour.
3. No. Over the hour: 3 minutes at 10% is about 0.5% errors averaged over 60 minutes, below
   the 1.44% threshold. The 5-minute window crosses it, but the condition needs both.
4. `group_by` on the route: group by the labels that identify the problem (for example
   `alertname`, `service`, `cluster`) and leave out `pod` and `instance`.
5. An inhibit rule with the page as source, the ticket as target, and `equal: [service]`
   (or the SLO label), so it only applies to the same service.
6. An always-firing alert sent on a short repeat interval to an external system that pages
   when the heartbeat stops. A dead Prometheus or Alertmanager can't send anything, so only
   something outside can notice the silence.

</details>

## Further reading

- *The Site Reliability Workbook* (Google): ch. 2, "Implementing SLOs", and ch. 5,
  "Alerting on SLOs" (the multi-window, multi-burn-rate table), free at
  [sre.google/workbook](https://sre.google/workbook/alerting-on-slos/).
- *Site Reliability Engineering* (Google): ch. 4, "Service Level Objectives", ch. 6,
  "Monitoring Distributed Systems", ch. 3, "Embracing Risk" (error budgets), free at
  [sre.google/sre-book](https://sre.google/sre-book/service-level-objectives/).
- *Cloud Native DevOps with Kubernetes*, 2nd ed. (Domingus, Arundel): ch. 16 (alerting
  philosophy, on-call, Alertmanager).
- *Production Kubernetes* (Rosso et al.): ch. 9 (alerting, Alertmanager, dead man's switch).
- *Go for DevOps* (Doak, Justice): ch. 9 (alerting rules and Alertmanager routing).
- Prometheus docs: [alerting rules](https://prometheus.io/docs/prometheus/latest/configuration/alerting_rules/),
  [Alertmanager concepts](https://prometheus.io/docs/alerting/latest/alertmanager/),
  [Alertmanager configuration](https://prometheus.io/docs/alerting/latest/configuration/),
  [alerting practices](https://prometheus.io/docs/practices/alerting/),
  [unit testing rules](https://prometheus.io/docs/prometheus/latest/configuration/unit_testing_rules/).
- Google Cloud: [SLO monitoring](https://cloud.google.com/stackdriver/docs/solutions/slo-monitoring),
  [alerting on burn rate](https://cloud.google.com/stackdriver/docs/solutions/slo-monitoring/alerting-on-budget-burn-rate),
  [GMP managed rule evaluation and alerting](https://cloud.google.com/stackdriver/docs/managed-prometheus/rules-managed),
  [PromQL alerting policies](https://cloud.google.com/monitoring/promql/create-promql-alerts-console).
