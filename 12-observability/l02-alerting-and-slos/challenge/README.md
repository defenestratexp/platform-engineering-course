# l02 challenge: an SLO that pages for outages and not for blips

**Type:** build to a contract (Prometheus rules and Alertmanager config, graded offline).
**Time:** 90-120 minutes.

Checkout pages on-call for every 5xx spike, including the ten-second ones during deploys,
and the team has started muting the channel. You are replacing that with an SLO: burn-rate
alerts that page for real outages, open a ticket for slow leaks, and say nothing about
blips; plus an Alertmanager configuration that sends each alert to the right place, once.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored) and finds or downloads the tools
cd work
promtool test rules tests.yml
```

If `promtool`, `amtool` or `alertmanager` is not on your PATH, `setup.sh` downloads pinned
releases (Prometheus 3.16.0 and Alertmanager 0.35.1, checksum-verified) once into
`.cache/` and prints their paths. `verify.sh` exits 2 if it can neither find nor download
them.

| File | What it is |
|---|---|
| `work/slo-rules.yml` | recording and alerting rules; one recording rule given as an example |
| `work/alertmanager.yml` | Alertmanager config; receivers defined, routing and inhibition not |
| `work/tests.yml` | your unit tests; one example |

## Contract: the SLO and its alerts

**SLO:** 99.9% of checkout requests succeed, over 30 days. **SLI:** among
`http_requests_total{service="checkout"}` (labels `job`, `service`, `instance`, `code`), the
fraction that did **not** return a 5xx. 4xx responses are successes. Other services share
the metric and must not affect checkout's alerts.

`work/slo-rules.yml` passes `promtool check rules` and defines:

| Alert | Fires when | `for` | Labels |
|---|---|---|---|
| `CheckoutErrorBudgetBurn` | burn rate > 14.4 over **both** 1 h and 5 m, **or** > 6 over **both** 6 h and 30 m | 2m | `severity="page"` |
| `CheckoutErrorBudgetBurn` | burn rate > 3 over **both** 1 d and 2 h, **or** > 1 over **both** 3 d and 6 h | 15m | `severity="ticket"` |
| `Watchdog` | always | none | `severity="none"` |

Both `CheckoutErrorBudgetBurn` alerts also carry `service="checkout"`, `team="checkout"` and
`slo="checkout-availability"`, and the annotations `summary` (one line) and `runbook_url`
(an http or https URL). Other labels are up to you.

## Contract: Alertmanager

`work/alertmanager.yml` passes `amtool check-config`, keeps the receivers as defined, and:

| An alert with | goes to |
|---|---|
| `alertname="Watchdog"` | `deadmans-switch` only |
| `env="staging"` (any severity) | `slack-platform` only: staging never pages |
| `severity="info"` or `severity="none"` (not Watchdog) | `blackhole` |
| `severity="page"` and `team="checkout"` | `pager-checkout` **and** `slack-checkout` |
| `severity="page"`, any other team | `pager-platform` |
| `severity="ticket"` | `tickets` |
| anything else | `slack-platform` |

- **Grouping:** page alerts that differ only in labels such as `instance` or `pod` arrive as
  **one** notification per `alertname` and `service`; different alert names are separate
  notifications.
- **Inhibition:** while a `severity="page"` alert is firing for a service, `severity="ticket"`
  alerts for the **same** `service` are suppressed. Tickets for other services are not, and
  a page is never suppressed.
- Choose sensible `group_wait`, `group_interval` and `repeat_interval` values; Watchdog
  should repeat often (it is a heartbeat).

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS (about 40 seconds)
```

`verify.sh` checks the rules, runs your tests, then runs its own scenarios with
`promtool test rules`: three healthy days while another service fails a third of its
requests; a 4-minute spike to 10% errors; 15 minutes at 10% errors and the minutes after
recovery; and 20 hours at 0.4% errors. At set times it reads the `ALERTS` series to see
which alerts are pending or firing. It then checks your annotations, runs `amtool config
routes test` for a dozen label sets, and starts a real Alertmanager with your config, posts
alerts to it and checks inhibition and grouping through its API.

## Rules

- No AI assistance. The tutorial, the SRE workbook chapter, `promtool --help`, `amtool
  --help` and the Prometheus and Alertmanager docs are your references.
- Before writing the alert, work out on paper when it should first fire in the fast-burn
  scenario (10% errors starting at minute 0, 99.9% SLO), and record it in `MY-NOTES.md`.
  Then write a test that checks your prediction.
- Don't edit `verify.sh`, `tools.sh` or `starter/`.
