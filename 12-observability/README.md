# 12 Observability and incidents

Metrics, logs, traces, Prometheus and alerting, SLOs, incident response and postmortems.
*(Domingus & Arundel; Cade)*

The lessons follow one signal at a time, then put them to work: metrics and PromQL (l01),
alerts built on SLOs and routed through Alertmanager (l02), logs and traces that can be
joined to one request (l03), and running an incident end to end (l04). They build on
[f10 The troubleshooting method](../00-fundamentals/f10-troubleshooting-method/),
[03 l08 OpenTelemetry in Go](../03-go-devops-tooling/l08-opentelemetry/) and
[02 l05 Debugging concurrency](../02-go-concurrency/l05-debugging-concurrency/) (pprof), and
don't repeat them. Each lesson shows the Google Cloud managed equivalent (Managed Service
for Prometheus, Cloud Monitoring SLOs, Cloud Logging, Cloud Trace) and where it differs.

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [Metrics and Prometheus: metric types, cardinality, RED/USE, scraping on Kubernetes, PromQL, recording rules](l01-metrics-and-prometheus/) | build: seven recording rules (error ratio, p99 from a histogram, saturation ...) graded by `promtool test rules` on hidden series | promtool (downloaded if missing) |
| l02 | [Alerting and SLOs: error budgets, multi-window burn-rate alerts, Alertmanager routing, grouping, inhibition](l02-alerting-and-slos/) | build: SLO burn-rate alerts that page for outages but not blips, plus an Alertmanager config; graded by promtool scenarios, `amtool` route tests and a live Alertmanager | promtool, amtool, alertmanager (downloaded if missing), python3 |
| l03 | [Logs and traces: structured logging with slog, log pipelines, W3C trace context by hand, exemplars, sampling](l03-logs-and-traces/) | break/fix: three Go services whose traces fall apart between hops and whose logs can't be tied to a request | Go 1.25+ |
| l04 | [Incident response: roles, severity, mitigate first, communication, blameless postmortems](l04-incident-response/) | incident sim: a release takes orders down; mitigate, fix forward, then write the postmortem | k3d `practice`, kubectl, python3 |

Order: l01 → l02 (l02's alerts use l01's ratios). l03 and l04 can be done in either order
after l01. The drills below are extra practice: d1 and d2 after l01-l02, d3 after l02.

## Prerequisites

- [f10 The troubleshooting method](../00-fundamentals/f10-troubleshooting-method/), and
  [05 Kubernetes core](../05-kubernetes-core/) l02 (resources, OOM kills) for l04.
- [03 l08 OpenTelemetry in Go](../03-go-devops-tooling/l08-opentelemetry/) before l03.

## Drills

Ported drills are break/fix or build-to-spec exercises in `drills/<slug>/`, each with `README.md` (the ticket), `setup.sh`, `verify.sh`, `teardown.sh` and `MY-NOTES.md`. Same contract as every challenge: `verify.sh` exits `0` pass, `1` fail, `2` not runnable. Kubernetes drills use the k3d context `k3d-practice` and their own `drill-*` namespace; `teardown.sh` deletes it.

| Drill | Title | Budget | Needs |
|---|---|---|---|
| [d1](drills/d1-promql-and-alerts/) `d1-promql-and-alerts` | Observability: the alert that never fires and the one that always does *(planned: spec only)* | ~40m | see Setup |
| [d2](drills/d2-metric-cardinality/) `d2-metric-cardinality` | Metrics: 2,000 requests, 27,857 time series *(planned: spec only)* | ~35m | see Setup |
| [d3](drills/d3-alerts-went-quiet/) `d3-alerts-went-quiet` | Alerting: a six-hour outage and a silent pager *(planned: spec only)* | ~45m | see Setup |
