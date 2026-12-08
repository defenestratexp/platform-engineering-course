# l01 challenge: seven questions, seven recording rules

**Type:** build to a contract (PromQL recording rules, graded offline). **Time:** 60-90 minutes.

The platform team is replacing a pile of ad-hoc dashboard queries with shared recording
rules, so every dashboard and alert answers the same question the same way. You own the
first seven. Each answers one question about the HTTP services and nodes, and each must
give the right answer on data you have never seen, including the awkward cases real data
has: several instances per service, a service with no errors at all, a counter that reset
when a pod restarted, and metrics whose label sets don't line up.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored) and finds or downloads promtool
cd work
promtool test rules tests.yml
```

If `promtool` is not on your PATH, `setup.sh` downloads a pinned Prometheus release
(3.16.0, about 110 MB, checksum-verified) once into `.cache/` and prints the path to use.
`verify.sh` exits 2 (not runnable) if it can neither find nor download it.

| File | What it is |
|---|---|
| `work/rules.yml` | your recording rules; the first one is done as an example |
| `work/tests.yml` | your unit tests, with sample series; one example test |

## The metrics

| Metric | Type | Labels |
|---|---|---|
| `http_requests_total` | counter | `job`, `service`, `instance`, `code` (HTTP status) |
| `http_request_duration_seconds_bucket` | histogram buckets | `job`, `service`, `instance`, `le` (0.05, 0.1, 0.25, 0.5, 1, +Inf) |
| `http_request_duration_seconds_count` | histogram count | `job`, `service`, `instance` |
| `node_cpu_seconds_total` | counter | `job`, `instance`, `cpu`, `mode` (`idle`, `user`, ...) |
| `node_load1` | gauge | `job`, `instance` |

## Contract

`work/rules.yml` passes `promtool check rules` and records exactly these series. Each
result carries **only** the label shown (`service` or `instance`), one series per service
or per node that appears in the input, at any evaluation time with at least an hour of data.

| Record | Question it answers |
|---|---|
| `service:http_requests:rate5m` | requests per second per service, over 5 minutes (done) |
| `service:http_requests_errors:ratio_rate5m` | fraction of requests (0-1) that returned a 5xx, over 5 minutes. 4xx are not errors. A service with no 5xx reports **0**, not nothing |
| `service:http_request_duration_seconds:p99_5m` | 99th-percentile latency in seconds across **all** instances of the service, over 5 minutes |
| `service:http_requests_slow:ratio_rate5m` | fraction of requests (0-1) slower than 0.25 s, over 5 minutes |
| `service:http_requests_errors:increase1h` | number of 5xx responses in the last hour (0 for a service with none) |
| `instance:node_cpu_utilisation:ratio_rate5m` | fraction of CPU time (0-1) the node was not idle, averaged over its CPUs, over 5 minutes |
| `instance:node_load1_per_cpu:ratio` | 1-minute load average divided by the node's number of CPUs |

Your own `work/tests.yml` must pass too (verify.sh runs it). Write at least one test per
rule, with the expected value worked out on paper first.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS
```

`verify.sh` runs `promtool check rules`, your tests, then its own unit tests: a different
set of series with known answers. For every rule it checks the number of result series,
their labels, and the value. A failing check prints the expression the grader evaluated
and what your rule produced (`got: nil` means no series at all).

## Rules

- No AI assistance. The tutorial, `promtool --help` and the Prometheus docs (functions,
  operators, unit testing) are your references.
- Before writing each rule, write its test, and predict the value by hand from the sample
  series. Record the arithmetic in `MY-NOTES.md`.
- Don't edit `verify.sh`, `tools.sh` or `starter/`.
