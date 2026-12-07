# 12 Observability and incidents

Metrics, logs, traces, Prometheus and alerting, SLOs, incident response and postmortems.
*(Domingus & Arundel; Cade)*

Lessons for this module are 📋 planned; see [CURRICULUM.md](../CURRICULUM.md). The drills below
are ready now.

## Drills

Ported drills are break/fix or build-to-spec exercises in `drills/<slug>/`, each with `README.md` (the ticket), `setup.sh`, `verify.sh`, `teardown.sh` and `MY-NOTES.md`. Same contract as every challenge: `verify.sh` exits `0` pass, `1` fail, `2` not runnable. Kubernetes drills use the k3d context `k3d-practice` and their own `drill-*` namespace; `teardown.sh` deletes it.

| Drill | Title | Budget | Needs |
|---|---|---|---|
| [d1](drills/d1-promql-and-alerts/) `d1-promql-and-alerts` | Observability: the alert that never fires and the one that always does *(planned: spec only)* | ~40m | see Setup |
| [d2](drills/d2-metric-cardinality/) `d2-metric-cardinality` | Metrics: 2,000 requests, 27,857 time series *(planned: spec only)* | ~35m | see Setup |
| [d3](drills/d3-alerts-went-quiet/) `d3-alerts-went-quiet` | Alerting: a six-hour outage and a silent pager *(planned: spec only)* | ~45m | see Setup |
