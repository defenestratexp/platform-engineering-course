# l01 Metrics and Prometheus: what to measure, how it is collected, how to ask it questions

By the end you can choose the right metric type and labels for a measurement, explain how
Prometheus finds and scrapes targets on Kubernetes, tell kube-state-metrics, cAdvisor and
node-exporter apart, and write the PromQL a platform team uses every day: rates, error
ratios, latency percentiles from histograms, saturation, and the recording rules that
precompute them.

## Why it matters on a platform team

On an estate with hundreds of services, nobody reads raw logs to learn whether things are
fine. Dashboards, alerts, autoscalers and SLOs all sit on top of metrics, and the platform
team usually owns the pipeline: the collectors, the rules, the cost of every time series.
A wrong query (an averaged percentile, a ratio that silently drops a service) looks
plausible on a graph and misleads everyone who trusts it. A careless label can multiply
the bill or knock the metrics backend over.

## Concepts

### A metric is a stream of numbers with a name and labels

A **time series** is a metric name plus a set of **labels** (key/value pairs), with a
sequence of timestamped float values:

```
http_requests_total{service="checkout", route="/pay", code="500", pod="checkout-7d9f-abcde"}
```

Every distinct combination of label values is a **separate series**, stored and indexed
separately. That is what makes labels powerful (you can slice by any of them later) and
what makes them dangerous (see cardinality, below).

Prometheus has four metric types. Only the first two exist in storage; the others are
conventions built from them.

| Type | Behaviour | Examples | Query it with |
|---|---|---|---|
| **Counter** | only goes up; resets to 0 when the process restarts | requests served, errors, bytes sent, CPU seconds used | `rate()`, `increase()`; never the raw value |
| **Gauge** | goes up and down | memory in use, queue length, temperature, replicas | the value itself, `avg_over_time()`, `max_over_time()` |
| **Histogram** | a set of counters: one per bucket (`_bucket{le="…"}`), plus `_sum` and `_count` | request latency, response size | `histogram_quantile()` over `rate()` of the buckets |
| **Summary** | quantiles computed inside the process (`{quantile="0.99"}`), plus `_sum` and `_count` | latency in older client code | read as is; **cannot be aggregated** across instances |

Histogram buckets are **cumulative**: `le="0.25"` ("less than or equal to 0.25 seconds")
counts every request that took 0.25 s or less, including the ones also counted in
`le="0.1"`. The `le="+Inf"` bucket equals `_count`. Choose bucket boundaries around the
thresholds you care about (your SLO's latency target should be a boundary), because a
percentile is only as precise as the buckets around it.

> Prometheus also has **native histograms**, which store exponential buckets in a single
> series and need no bucket list up front. They are the direction of travel; classic
> histograms like the ones in this lesson are still what most exporters emit.

### Labels and cardinality

**Cardinality** is the number of series a metric produces: the product of the number of
values of each label. `http_requests_total` with 20 routes, 6 status codes and 50 pods is
6,000 series. Add a `user_id` label with 100,000 users and it is 600 million, which no
Prometheus survives.

Rules of thumb:

- A label value should come from a **small, bounded set**: route templates (`/orders/{id}`,
  not `/orders/8812`), status codes, method, region, a few tenant tiers.
- **Never** put IDs (user, request, order, trace), email addresses, full URLs, raw error
  messages or timestamps in labels. Those belong in logs and traces (l03).
- Every series costs memory in Prometheus (the head block keeps recent series in RAM) and
  money in a managed backend that bills per sample. Pod-name labels churn on every
  rollout, so even "bounded" labels add up on a busy cluster.
- To find the worst offenders: `topk(10, count by (__name__) ({__name__=~".+"}))`, or the
  TSDB status page (`/tsdb-status`) in the Prometheus UI.

### What to measure: RED, USE and the four golden signals

Three overlapping checklists keep dashboards consistent across hundreds of services, so an
on-call engineer can read a service they have never seen:

- **RED**, for anything that serves requests: **R**ate (requests per second), **E**rrors
  (failed requests, as a *fraction* of the rate), **D**uration (latency, as percentiles).
- **USE**, for resources (CPU, memory, disks, network links, connection pools):
  **U**tilisation (how busy), **S**aturation (how much work is queued waiting for it),
  **E**rrors.
- Google SRE's **four golden signals**: latency, traffic, errors and saturation. That is
  RED plus saturation.

Two details matter in practice. Measure the latency of **successful and failed requests
separately** (a fast 500 should not make the latency graph look better). And use
**percentiles, not averages**: a mean hides the slow tail that users notice, and the
p99 of one service becomes a common experience once a page fans out to twenty of them.

### How Prometheus collects: the pull model

Prometheus **pulls**. Each target exposes its current values over HTTP (by convention at
`/metrics`, in the text exposition format), and Prometheus **scrapes** every target on an
interval (often 15-60 s), timestamps the values and appends them to its local time-series
database (TSDB). For every scrape it also writes a synthetic series `up{job, instance}`:
`1` when the scrape worked, `0` when it did not. `up == 0` is the first thing to check
when a graph goes flat.

```
# HELP http_requests_total Requests served.
# TYPE http_requests_total counter
http_requests_total{route="/pay",code="200"} 18231
http_requests_total{route="/pay",code="500"} 12
```

Pull has practical benefits: Prometheus knows when a target is down (the scrape fails),
you can curl any target to see what it exposes, and targets need no knowledge of where
metrics go. Short-lived batch jobs that may finish between scrapes push to a
**Pushgateway** instead, which Prometheus then scrapes. OpenTelemetry SDKs can also
**push** metrics over OTLP to a collector, which can expose or remote-write them in
Prometheus form (see 03 l08).

Prometheus stores data locally and keeps it for a limited time (15 days by default). For
long retention and a global view across clusters, it **remote-writes** to a long-term store
(Thanos, Cortex, Mimir, or a managed service).

### Service discovery on Kubernetes

Pods come and go too fast for a static target list. Prometheus asks the Kubernetes API
instead (`kubernetes_sd_configs`) with a **role**: `node`, `pod`, `service`, `endpoints`,
`endpointslice` or `ingress`. Each discovered object becomes a candidate target carrying
**meta labels** such as `__meta_kubernetes_namespace`, `__meta_kubernetes_pod_name` and
`__meta_kubernetes_pod_label_app`. **Relabeling** rules then decide which candidates to
keep and which meta labels to copy onto the series; everything starting with `__` is
dropped after relabeling.

In practice you rarely write that by hand. The **Prometheus Operator** (installed by the
`kube-prometheus-stack` Helm chart) generates the scrape config from custom resources:

```yaml
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: checkout
  namespace: shop
  labels: {release: kube-prometheus-stack}   # must match the Prometheus CR's serviceMonitorSelector
spec:
  selector:
    matchLabels: {app: checkout}             # which Services
  endpoints:
    - port: metrics                          # the Service port *name*, not the number
      interval: 30s
```

`PodMonitor` does the same for pods without a Service, and `PrometheusRule` holds rules.
The operator selects all of these **by label**: a monitor without the label the
`Prometheus` resource selects on is silently ignored, which is the most common reason a
new service "has no metrics".

### Where Kubernetes metrics come from

Three sources, easy to confuse:

| Source | What it is | Answers | Example series |
|---|---|---|---|
| **cAdvisor** | built into the kubelet, scraped at `/metrics/cadvisor` on each node | how much a *container* is actually using | `container_cpu_usage_seconds_total`, `container_memory_working_set_bytes`, `container_cpu_cfs_throttled_periods_total` |
| **kube-state-metrics** | a Deployment that watches the API server | what the *objects* say: desired vs actual state | `kube_deployment_status_replicas_unavailable`, `kube_pod_container_status_restarts_total`, `kube_pod_container_resource_limits` |
| **node-exporter** | a DaemonSet on every node | the *machine*: CPU, memory, disks, filesystems, network | `node_cpu_seconds_total`, `node_load1`, `node_filesystem_avail_bytes` |

**metrics-server** is a fourth thing: it serves the Kubernetes Metrics API for
`kubectl top` and the Horizontal Pod Autoscaler, keeps only the latest values, and is not
part of Prometheus at all.

Typical combinations: memory used against the limit is cAdvisor's working set divided by
kube-state-metrics' limit; "is this Deployment short of replicas" is kube-state-metrics;
"is the node's disk filling" is node-exporter.

### PromQL essentials

PromQL has two kinds of value you'll use constantly: an **instant vector** (one sample per
series, at the evaluation time) and a **range vector** (`[5m]`: every sample per series in
the last five minutes). Functions like `rate` turn a range vector into an instant vector.

**`rate`, `irate`, `increase`**

- `rate(c[5m])`: the per-second average increase of a counter over the window. It handles
  **counter resets** (a drop in value is treated as a restart from zero) and extrapolates to
  the window edges. This is the default for graphs and alerts.
- `irate(c[5m])`: uses only the **last two samples** in the window. Spiky and responsive;
  good for a zoomed-in debugging graph, bad for alerts (it ignores everything else in the
  window).
- `increase(c[1h])`: the total increase over the window. It is exactly `rate × window`, so
  it can be fractional (the extrapolation), which surprises people expecting a whole number
  of requests.
- Make the window at least **four times the scrape interval**, so it always holds enough
  samples. With a 30 s scrape interval, `[1m]` sometimes holds only one sample and returns
  nothing.
- Always `rate` **before** you `sum`. `sum` then `rate` (only possible with subqueries or
  recording rules) mixes counters that reset at different times and produces nonsense.

**Aggregation**

```promql
sum by (service) (rate(http_requests_total[5m]))        # keep only the service label
sum without (pod, instance) (rate(http_requests_total[5m]))  # drop these, keep the rest
topk(5, sum by (route) (rate(http_requests_total[5m])))
```

**Error ratio.** Divide errors by total, both aggregated by the same labels:

```promql
sum by (service) (rate(http_requests_total{code=~"5.."}[5m]))
/
sum by (service) (rate(http_requests_total[5m]))
```

A trap: a service with **no** 5xx responses has no series matching `code=~"5.."`, so the
numerator has no series for it and the division returns nothing for that service. On a
dashboard it simply disappears; in an alert it can never fire. Give the numerator a zero
for those services, for example by appending `or <the denominator> * 0` inside it.

**Vector matching.** Binary operators between two vectors match series with **exactly the
same labels** (ignoring the metric name). `node_load1` has `{instance, job}`; `count by
(instance) (...)` has `{instance}`; dividing one by the other matches nothing and returns an
empty result, silently. Fix it by making the label sets equal (aggregate both sides by the
same labels) or by saying which labels to match with `on(instance)` / `ignoring(job)`.
When one side has many series per match (for example many containers per pod limit), add
`group_left` or `group_right`.

**Percentiles from histograms**

```promql
histogram_quantile(0.99,
  sum by (service, le) (rate(http_request_duration_seconds_bucket[5m])))
```

Read it inside out: per-second rate of every bucket counter; **sum across instances keeping
`le`** (and whatever you want to group by); then estimate the 99th percentile by finding
the bucket where 99% of requests fall and interpolating linearly inside it. Two rules:

- **Aggregate buckets, then compute the quantile.** Averaging per-pod p99s is not a p99 of
  anything; one slow pod among ten barely moves the average while 10% of users suffer.
- The result is an **estimate** bounded by bucket edges. If the quantile falls in the
  `+Inf` bucket, the answer is the highest finite bucket boundary: the true value is
  "somewhere above that".

Often a better question than "what is p99" is "what fraction of requests were slower than
the target": `1 - (bucket{le="0.25"} rate / count rate)`. It is exact (no interpolation),
aggregates correctly, and maps directly onto a latency SLO (l02).

**Saturation**

```promql
# CPU utilisation per node (busy fraction, averaged across its CPUs)
1 - avg by (instance) (rate(node_cpu_seconds_total{mode="idle"}[5m]))

# CPU saturation: run queue per CPU (above 1 means work is waiting)
sum by (instance) (node_load1) / count by (instance) (node_cpu_seconds_total{mode="idle"})

# Container CPU throttling: fraction of scheduling periods in which the limit was hit
sum by (namespace, pod) (rate(container_cpu_cfs_throttled_periods_total[5m]))
/ sum by (namespace, pod) (rate(container_cpu_cfs_periods_total[5m]))

# Memory against the limit
sum by (namespace, pod, container) (container_memory_working_set_bytes{container!=""})
/ on (namespace, pod, container)
  sum by (namespace, pod, container) (kube_pod_container_resource_limits{resource="memory"})
```

### Recording rules

A **recording rule** evaluates an expression on a schedule and stores the result as a new
series. Use one when a query is expensive (dashboards that sum thousands of series every
refresh), when alerts and dashboards should share exactly the same definition, or when you
need a long window of something that is costly to compute on the fly.

```yaml
groups:
  - name: http-red
    interval: 30s          # optional; defaults to the global evaluation_interval
    rules:
      - record: service:http_requests:rate5m
        expr: sum by (service) (rate(http_requests_total[5m]))
```

Name them **`level:metric:operations`**: the labels the result keeps (`service`), the
source metric (`http_requests`), and what was done to it (`rate5m`, `ratio_rate5m`,
`p99_5m`). Then anyone reading a dashboard knows what a series means and where it came from.

### Testing rules offline with promtool

`promtool` ships with Prometheus. `promtool check rules FILE` checks syntax and PromQL;
`promtool test rules TESTFILE` runs unit tests: you declare input series in a compact
notation, the tool evaluates your rules over them, and you assert the results at given
times. The notation `'0+60x10'` means 0, 60, 120 ... 600: eleven samples, one per
`interval`. That is a counter growing by 60 per interval, i.e. 1 per second when the
interval is 1m. This is how rules get reviewed in CI without a running Prometheus.

## Try it

Get `promtool` (the challenge's `setup.sh` downloads a pinned release if it is not on your
PATH), then write a scratch test:

```bash
mkdir -p /tmp/promql && cd /tmp/promql
cat > rules.yml <<'EOF'
groups:
  - name: scratch
    rules:
      - record: job:requests:rate5m
        expr: sum by (job) (rate(requests_total[5m]))
EOF
cat > test.yml <<'EOF'
rule_files: [rules.yml]
evaluation_interval: 1m
tests:
  - interval: 1m
    input_series:
      - series: 'requests_total{job="api",instance="a"}'
        values: '0+60x20'           # 1 per second
      - series: 'requests_total{job="api",instance="b"}'
        values: '0+120x9 0+120x10'  # 2 per second, and a restart (reset to 0) at minute 10
    promql_expr_test:
      - expr: job:requests:rate5m
        eval_time: 15m
        exp_samples:
          - labels: 'job:requests:rate5m{job="api"}'
            value: 3
      - expr: irate(requests_total{instance="b"}[5m])
        eval_time: 15m
        exp_samples:
          - labels: '{job="api",instance="b"}'
            value: 2
EOF
promtool test rules test.yml
```

Expect `SUCCESS`. Now break it on purpose and read what promtool says:

1. Change the rule to `sum(rate(requests_total[5m]))`. The result loses the `job` label;
   promtool prints `exp` and `got` with different label sets.
2. Change `value: 3` to `value: 4`. You see the actual value, 3.
3. Replace the reset (`0+120x9 0+120x10`) with a steady `0+120x20` and confirm the rate is
   the same: `rate` hides the restart. Then evaluate `delta(requests_total{instance="b"}[5m])`
   at 11m and see why `delta` is for gauges only.

If you have a cluster with Prometheus (for example `kube-prometheus-stack` on the k3d
`practice` cluster), try the saturation queries above in the Prometheus UI
(`kubectl port-forward svc/<prometheus service> 9090`), and look at `/targets` and
`/tsdb-status`.

## Common mistakes

- **Graphing a counter's raw value.** It only goes up and resets on restarts. Wrap it in
  `rate()`.
- **`rate` window too short.** `rate(x[30s])` with a 30 s scrape interval returns nothing
  half the time. Use at least four scrape intervals.
- **Averaging percentiles,** or using a summary's `quantile` label across pods. Aggregate
  histogram buckets with `sum by (le, ...)`, then call `histogram_quantile`.
- **Forgetting `le` in the `by` clause.** `histogram_quantile(0.99, sum by (service) (...))`
  returns nothing (or `NaN`): without `le` there are no buckets left to interpolate between.
- **A ratio that drops series.** No errors means no numerator series means no result. The
  dashboard shows fewer services than exist, and the alert for them can never fire.
- **Silent vector-matching failures.** Two sides with different label sets produce an empty
  result, not an error. If a query returns nothing, run each side on its own and compare the
  labels.
- **Bucket label formats.** Prometheus 3 normalises classic histogram `le` values at scrape
  time to float form (`le="1"` is stored as `le="1.0"`), so selectors on a specific bucket
  must match the stored form. Check with a plain `{le=~"1.*"}` query.
- **Unbounded labels.** A deploy that adds `path="/orders/8812"` instead of the route
  template can multiply series by thousands within an hour. Watch the series count on the
  TSDB status page after every instrumentation change.
- **Missing data looks like healthy data.** A target that stops being scraped produces no
  errors. Alert on `up == 0` and use `absent()` for series that must exist.

## AWS ↔ GCP

On a large GKE estate the metrics pipeline is usually **Google Cloud Managed Service for
Prometheus** (GMP) rather than self-run Prometheus servers:

| Concern | Self-run Prometheus | GMP on GKE | AWS equivalent |
|---|---|---|---|
| Scrape config | `ServiceMonitor` / `PodMonitor` (Prometheus Operator) | `PodMonitoring` (namespaced) and `ClusterPodMonitoring`; managed collectors run as a DaemonSet, enabled by default on recent GKE versions | Amazon Managed Service for Prometheus with an agent (ADOT collector or a Prometheus in agent mode) remote-writing |
| Storage and retention | local TSDB (default 15 days), remote write to Thanos, Mimir and similar for long term | Monarch, Google's global time-series store; long retention, queried globally across clusters and regions | AMP workspace |
| Rules | `PrometheusRule` | `Rules`, `ClusterRules`, `GlobalRules`, evaluated by a managed rule evaluator | AMP rule groups |
| Query | PromQL in Prometheus UI or Grafana | PromQL in Cloud Monitoring (Metrics Explorer) or Grafana via a data source | PromQL via Grafana / Amazon Managed Grafana |
| Cost model | your nodes and disks | per sample ingested: cardinality and scrape interval are line items | per sample ingested and stored |
| Kubernetes metrics | kube-state-metrics, cAdvisor, node-exporter you deploy | GKE system metrics and optional managed kube-state-metrics and cAdvisor/kubelet packages | Container Insights or self-deployed exporters |

What changes for you: the CRDs have different names and fields; `PodMonitoring` selects
pods directly, with no Service required; the global view across clusters exists by default,
so a query without a `cluster` or `location` filter covers the whole fleet; and every label
you add is billed. PromQL itself stays the same.

## Check yourself

1. Which of these should be a counter, which a gauge: bytes written to disk, open file
   descriptors, pods ready, garbage-collection runs?
2. A dashboard shows p99 latency as `avg(http_request_duration_seconds{quantile="0.99"})`
   across ten pods. What is wrong, and what do you replace it with?
3. `sum by (service) (rate(errors_total[5m])) / sum by (service) (rate(requests_total[5m]))`
   shows three of the four services. Why is the fourth missing?
4. Where would you find (a) a container's actual memory use, (b) the memory limit in its
   spec, (c) whether a Deployment has all its replicas?
5. Why is `irate` a poor choice in an alert expression?
6. A team wants to add `customer_id` as a label on their request counter "to see per-customer
   error rates". What do you tell them, and what do you offer instead?

<details>
<summary>Answers</summary>

1. Counters: bytes written, GC runs (they only increase). Gauges: open file descriptors,
   pods ready (they go up and down).
2. Averaging quantiles is mathematically meaningless (and summaries cannot be aggregated).
   Expose a histogram and use
   `histogram_quantile(0.99, sum by (le) (rate(http_request_duration_seconds_bucket[5m])))`,
   or track the fraction of requests over the latency target.
3. The fourth service had no errors in the window, so the numerator has no series for it,
   and division only returns results where both sides have a matching series. Add a zero for
   it (`... or sum by (service) (rate(requests_total[5m])) * 0`).
4. (a) cAdvisor, `container_memory_working_set_bytes`; (b) kube-state-metrics,
   `kube_pod_container_resource_limits{resource="memory"}`; (c) kube-state-metrics,
   `kube_deployment_status_replicas_unavailable` (or available vs desired).
5. It looks only at the last two samples, so the alert reacts to a single scrape's spike
   and ignores the rest of the window. `rate` over a window smooths that and matches how
   the condition was meant.
6. Unbounded label values create a series per customer per route per code: cardinality
   explodes, Prometheus memory and the managed-service bill with it. Keep a bounded label
   such as tier or plan on the metric, and put the customer ID on spans and log lines (l03),
   where high-cardinality values are cheap and searchable.

</details>

## Further reading

- *Cloud Native DevOps with Kubernetes*, 2nd ed. (Justin Domingus, John Arundel): ch. 15
  (observability and monitoring) and ch. 16 (metrics in Kubernetes: RED, USE, percentiles,
  Prometheus).
- *Production Kubernetes* (Josh Rosso, Rich Lander, Alex Brand, John Harris): ch. 9
  (observability: Prometheus, the Operator, kube-state-metrics, cardinality, federation).
- *Go for DevOps* (John Doak, David Justice): ch. 9 (metrics with OpenTelemetry and
  Prometheus).
- *Site Reliability Engineering* (Google): ch. 6, "Monitoring Distributed Systems" (the
  four golden signals), free at [sre.google/sre-book](https://sre.google/sre-book/monitoring-distributed-systems/).
- Prometheus docs: [metric types](https://prometheus.io/docs/concepts/metric_types/),
  [naming](https://prometheus.io/docs/practices/naming/),
  [histograms and summaries](https://prometheus.io/docs/practices/histograms/),
  [querying basics](https://prometheus.io/docs/prometheus/latest/querying/basics/),
  [functions](https://prometheus.io/docs/prometheus/latest/querying/functions/),
  [operators and vector matching](https://prometheus.io/docs/prometheus/latest/querying/operators/),
  [recording rules](https://prometheus.io/docs/prometheus/latest/configuration/recording_rules/),
  [unit testing rules](https://prometheus.io/docs/prometheus/latest/configuration/unit_testing_rules/),
  [Kubernetes service discovery](https://prometheus.io/docs/prometheus/latest/configuration/configuration/#kubernetes_sd_config),
  [Prometheus 3 migration guide](https://prometheus.io/docs/prometheus/latest/migration/).
- [kube-state-metrics](https://github.com/kubernetes/kube-state-metrics/tree/main/docs),
  [Prometheus Operator API](https://prometheus-operator.dev/docs/api-reference/api/).
- Google Cloud: [Managed Service for Prometheus](https://cloud.google.com/stackdriver/docs/managed-prometheus),
  [managed collection](https://cloud.google.com/stackdriver/docs/managed-prometheus/setup-managed),
  [rule evaluation](https://cloud.google.com/stackdriver/docs/managed-prometheus/rules-managed),
  [cost controls](https://cloud.google.com/stackdriver/docs/managed-prometheus/cost-controls).
