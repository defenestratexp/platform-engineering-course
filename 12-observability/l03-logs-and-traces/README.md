# l03 Logs and traces: following one request through many services

By the end you can emit structured logs with `log/slog`, choose levels and sample noisy
logs, stamp every log line with the trace and span it belongs to, explain how logs travel
from a container to a backend on Kubernetes, propagate trace context across HTTP calls and
goroutines by hand, link metrics to traces with exemplars, and pick a trace sampling
strategy.

This lesson builds on [03 l08](../../03-go-devops-tooling/l08-opentelemetry/), which sets
up the OpenTelemetry SDK. Here the focus is what usually breaks in production: context
that gets lost between services, and logs that can't be joined to the request they came
from.

## Why it matters on a platform team

During an incident, metrics (l01) tell you *that* checkout is failing; a trace tells you
*which hop* failed for one request; the logs of that hop tell you *what* it was doing. That
chain only works if every service propagates context and every log line carries the trace
ID. One service that drops the `traceparent` header, or one goroutine started with
`context.Background()`, breaks the chain for everything behind it. Platform teams own the
log pipeline, the tracing backend and the shared libraries, and they are the ones asked
"why is this trace missing half its spans?".

## Concepts

### Structured logs

A **structured** log line is a record of named fields, usually one JSON object per line,
instead of a sentence:

```json
{"time":"2026-03-02T10:14:07.120Z","level":"ERROR","msg":"payment declined","service":"checkout","order_id":"o-8812","provider":"bank-a","latency_ms":412}
```

Machines can filter and aggregate it (`level=ERROR AND provider=bank-a`) without a regex
that breaks the next time someone rewords the message. Keep the `msg` short and constant
("payment declined") and put the variable parts in fields; then you can count occurrences
of one message across a fleet.

Go's standard library has had a structured logger since 1.21, `log/slog`:

```go
logger := slog.New(slog.NewJSONHandler(os.Stdout, &slog.HandlerOptions{Level: slog.LevelInfo}))
logger = logger.With("service", "checkout")            // every line from this logger gets the field

logger.Info("payment declined", "order_id", id, "provider", p, "latency_ms", ms)
logger.InfoContext(ctx, "payment declined", "order_id", id)   // same, and passes ctx to the handler
logger.LogAttrs(ctx, slog.LevelWarn, "slow call", slog.Duration("took", d))  // typed, no allocations for key/value pairs
```

A `slog.Logger` is a front end; the **Handler** decides what a record becomes. A handler is
an interface with four methods (`Enabled`, `Handle`, `WithAttrs`, `WithGroup`), so you can
wrap one to add fields, redact secrets or route records, and every call site benefits:

```go
type redact struct{ slog.Handler }

func (h redact) Handle(ctx context.Context, r slog.Record) error {
	out := slog.NewRecord(r.Time, r.Level, r.Message, r.PC)
	r.Attrs(func(a slog.Attr) bool {
		if a.Key == "password" || a.Key == "token" {
			a = slog.String(a.Key, "[redacted]")
		}
		out.AddAttrs(a)
		return true
	})
	return h.Handler.Handle(ctx, out)
}
func (h redact) WithAttrs(as []slog.Attr) slog.Handler { return redact{h.Handler.WithAttrs(as)} }
func (h redact) WithGroup(n string) slog.Handler { return redact{h.Handler.WithGroup(n)} }
```

Note that `WithAttrs` and `WithGroup` must return the wrapper again; returning the inner
handler silently drops your wrapper for any logger created with `.With(...)`.

### Levels and sampling

- **DEBUG**: detail for developers; off in production by default.
- **INFO**: normal, notable events (a request handled, a job finished).
- **WARN**: something unexpected that the code handled (a retry, a fallback).
- **ERROR**: an operation failed and someone may need to look.

Make the level changeable at runtime (a `slog.LevelVar` set from an admin endpoint or a
signal) so you can turn on DEBUG for one pod during an incident without a redeploy.

Logs cost money at scale: ingestion, storage, indexing, all per gigabyte. Ways to cut
volume without losing what matters:

- Don't log per request at INFO on hot paths; a metric counts requests far more cheaply.
- **Sample** repetitive lines: keep the first N per second of each message, or one in a
  hundred successes, but **every** error.
- Drop or downsample at the pipeline (exclusion filters) rather than in code, so you can
  change your mind without a deploy.

### Correlation IDs and trace IDs

A **correlation ID** (or request ID) is a value generated at the edge and passed along with
a request, so every log line about it can be found together. A **trace ID** does the same
job and more: it also links the spans that show timing and the parent/child structure. If
you have tracing, use the trace ID as your correlation ID and log it on every line; don't
invent a second one.

To do that without touching every call site, put the logic in the handler: on each record,
read the span from the `ctx` passed to `InfoContext` and add `trace_id` and `span_id`. Then
the only rule for application code is "use the `...Context` variants and pass the request's
context". A plain `logger.Info(...)` has no context, so it can't be correlated.

### Getting logs off the node

On Kubernetes the expected contract is simple: **write logs to stdout and stderr**. The
container runtime writes each container's streams to files on the node (under
`/var/log/pods/` and `/var/log/containers/`), and the kubelet rotates them. A **node
agent**, typically **Fluent Bit** running as a DaemonSet, tails those files, parses them
(JSON lines become fields), enriches each record with Kubernetes metadata (namespace, pod,
container, labels) and forwards it to a backend: Loki, Elasticsearch, Cloud Logging,
CloudWatch Logs, or an OpenTelemetry Collector.

Alternatives exist (a sidecar per pod, or the application shipping logs itself), but a node
agent keeps applications ignorant of the backend and gives the platform one place to filter,
redact and route. The cost is shared fate: one pod logging 50 MB/s can starve the agent for
its neighbours, so set per-container rate limits and buffer limits.

`kubectl logs` reads those same node files through the kubelet, so it only has what is still
on the node: after a pod is deleted or its node is gone, the central backend is the only
copy. Kubernetes **Events** (`kubectl get events`) are separate API objects kept for about an
hour; export them if you want them in a postmortem.

### Traces across services, by hand

A trace is a tree of spans sharing one **trace ID**; each span has its own **span ID** and
the ID of its **parent**. Inside a process, the current span travels in Go's
`context.Context`. Across a network hop, it travels in the **W3C Trace Context** header:

```
traceparent: 00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01
             │  │                                │                └ flags: 01 = sampled
             │  │                                └ parent-id: the caller's span (16 hex)
             │  └ trace-id (32 hex)
             └ version (00; ff is invalid)
```

The rules from the specification that matter most:

- IDs are lowercase hex, and an **all-zero** trace ID or parent ID is invalid.
- A receiver that gets an invalid header **ignores it** and starts a new trace, rather than
  failing the request.
- The `parent-id` is the span that **made the call**. In a well-instrumented caller, that is
  a **client** span created for the outgoing request, so the callee's server span becomes a
  child of the client span, and the tree shows the network hop.

The work at each hop is the same three steps:

```go
// server side: continue the caller's trace
ctx := r.Context()
if sc, ok := extract(r.Header); ok {
	ctx = contextWithRemoteParent(ctx, sc)
}
ctx, span := start(ctx, "POST /orders", server)     // child of the remote parent
defer span.End()

// client side: a span for the call, and its IDs in the header
ctx, call := start(ctx, "call inventory", client)    // child of the server span
req, _ := http.NewRequestWithContext(ctx, http.MethodPost, url, body)
inject(ctx, req.Header)                              // the CLIENT span's IDs
resp, err := http.DefaultClient.Do(req)
call.End()
```

OpenTelemetry's `otelhttp` does exactly this for you (03 l08), but the failures are the
same whether you wrote the code or a library did:

- **A new context in a goroutine.** `go work(context.Background())` cuts the goroutine's
  spans off from the request. Pass the request's `ctx`, and if the work must outlive the
  request, create a new context that keeps the span (`context.WithoutCancel(ctx)`), not an
  empty one.
- **Injecting the wrong context.** Injecting the server span's context instead of the
  client span's makes the callee's span a sibling of the call, not its child.
- **A client that doesn't inject at all**, often a second HTTP client someone created
  without the instrumented transport.
- **Asynchronous hops.** Queues and topics need the same three steps with message
  attributes or headers in place of HTTP headers; a consumer that ignores them starts a new
  trace for every message.
- **Proxies and meshes** can create their own spans, but they cannot propagate context
  *through* your process; only your code knows which outgoing call belongs to which
  incoming request.

### Exemplars: from a metric to a trace

A latency histogram tells you p99 jumped; it can't show you one of the slow requests. An
**exemplar** is a sample attached to a metric data point that carries a trace ID: "this
bucket was incremented by the request in trace 4bf9...". In the OpenMetrics exposition
format it looks like:

```
http_request_duration_seconds_bucket{le="1"} 1287 # {trace_id="4bf92f3577b34da6a3ce929d0e0e4736"} 0.87 1741000000.123
```

Prometheus stores exemplars when started with `--enable-feature=exemplar-storage`, and
Grafana shows them as dots on a latency graph that open the trace. The OpenTelemetry SDK
records exemplars automatically for measurements made inside a sampled span. Exemplars only
help if the trace was **kept**, which is what sampling decides.

### Sampling strategies

Recording every span of every request is rarely affordable. Options:

- **Head sampling**: decide at the start of the trace, then every service honours the
  decision carried in the `sampled` flag (**parent-based** sampling). Cheap and consistent,
  but blind: it keeps 1% of everything, including 1% of the errors.
- **Tail sampling**: buffer all spans of a trace in a collector until it completes, then
  decide: keep every trace with an error, every trace slower than the SLO threshold, and a
  small percentage of the rest. Far more useful for incidents, but the collector needs
  memory, and all spans of a trace must reach the same collector instance (load-balance by
  trace ID).
- **Rate limiting**: keep at most N traces per second per service, so a traffic spike
  doesn't become a tracing bill spike.

A common production setup is parent-based head sampling at a generous rate in the SDKs,
then tail sampling in an OpenTelemetry Collector gateway before the backend.

## Try it

1. A context-aware handler in thirty lines. In a scratch module:

   ```go
   package main

   import (
   	"context"
   	"log/slog"
   	"os"
   )

   type reqKey struct{}

   type ctxHandler struct{ slog.Handler }

   func (h ctxHandler) Handle(ctx context.Context, r slog.Record) error {
   	if id, ok := ctx.Value(reqKey{}).(string); ok {
   		r.AddAttrs(slog.String("request_id", id))
   	}
   	return h.Handler.Handle(ctx, r)
   }
   func (h ctxHandler) WithAttrs(as []slog.Attr) slog.Handler { return ctxHandler{h.Handler.WithAttrs(as)} }
   func (h ctxHandler) WithGroup(n string) slog.Handler { return ctxHandler{h.Handler.WithGroup(n)} }

   func main() {
   	log := slog.New(ctxHandler{slog.NewJSONHandler(os.Stdout, nil)}).With("service", "demo")
   	ctx := context.WithValue(context.Background(), reqKey{}, "r-123")
   	log.InfoContext(ctx, "with context")
   	log.Info("without context")
   }
   ```

   `go run .` prints two JSON lines; only the first has `request_id`. Now change
   `WithAttrs` to return `h.Handler.WithAttrs(as)` and run it again: the `.With("service",
   ...)` logger has lost your wrapper, and neither line has the ID.

2. Decode a header by hand. For
   `00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01`, name the trace ID, the parent
   span ID and whether it is sampled. Which of these are invalid, and why:
   `00-00000000000000000000000000000000-b7ad6b7169203331-01`,
   `ff-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01`,
   `00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331`?

3. Watch a goroutine drop context. Start a span-carrying context, launch
   `go func() { log.InfoContext(context.Background(), "in goroutine") }()` and then with the
   outer `ctx`, and compare the lines.

## Common mistakes

- **Text logs, or JSON with variable messages.** `msg: "user 8812 failed login"` can't be
  counted; `msg: "login failed", user_id: 8812` can.
- **Logging without context.** `logger.Info` instead of `logger.InfoContext(ctx, ...)`: the
  line can't carry the trace ID, no matter how good the handler is.
- **A second logger.** One package still calls `log.Printf`, writing plain text to stderr.
  The pipeline either drops it or stores it unparsed, and it never has a trace ID.
- **`context.Background()` in goroutines and callbacks.** The most common reason a trace
  "stops" at a fan-out.
- **Parsing `traceparent` loosely.** Swapped fields, accepting uppercase or all-zero IDs, or
  failing the request on a bad header. Ignore invalid headers and start a new trace.
- **Secrets and personal data in logs.** Redact in a handler or in the pipeline, and keep
  request bodies out of logs by default.
- **High-cardinality values as metric labels "because they're in the logs anyway".** Trace
  IDs and user IDs belong in logs and spans, never in metric labels.

## AWS ↔ GCP

| Concern | Google Cloud (GKE) | AWS (EKS) |
|---|---|---|
| Node log agent | GKE's built-in logging agent (Fluent Bit based) ships container stdout/stderr to **Cloud Logging** by default | Fluent Bit DaemonSet (often via Container Insights) to **CloudWatch Logs** |
| Structured fields | JSON lines are parsed into `jsonPayload`; special keys are lifted out: `severity`, `message`, `logging.googleapis.com/trace` (as `projects/PROJECT_ID/traces/TRACE_ID`), `logging.googleapis.com/spanId`, `logging.googleapis.com/trace_sampled` | JSON is parsed for CloudWatch Logs Insights queries; X-Ray correlation through the trace ID field |
| Routing, retention, cost | the **Log Router**: sinks to buckets, BigQuery, Cloud Storage or Pub/Sub, and **exclusion filters** that drop logs before they are billed | subscription filters, retention per log group, Firehose to S3 |
| Logs to metrics | log-based metrics | metric filters |
| Traces | **Cloud Trace**; OpenTelemetry SDKs export via OTLP to a Collector with the Google Cloud exporter, or directly to the Cloud Trace OTLP endpoint | AWS X-Ray, via the AWS Distro for OpenTelemetry (ADOT) collector; X-Ray accepts W3C trace IDs |

What differs on GKE: if your JSON uses `level` instead of `severity`, Cloud Logging shows
every line as `DEFAULT` severity, so map the key (with slog's `ReplaceAttr`) or configure
the agent. To make the Logs Explorer link a log line to its trace in Cloud Trace, the trace
field must use the full `projects/.../traces/...` form. And exclusion filters are the main
cost lever: debug logs dropped at the router are never billed.

## Check yourself

1. Why should `msg` be a constant string, with the variable parts in fields?
2. Your custom slog handler adds `trace_id`, but lines from `logger.With("component",
   "db")` don't have it. What is the bug?
3. The gateway's spans and the inventory's spans show up as two separate traces. Name three
   places where context could have been lost.
4. In the header `00-…-b7ad6b7169203331-01`, which span should `b7ad6b7169203331` be in the
   caller's process, and what goes wrong in the trace view if it is the caller's server span
   instead?
5. Head sampling at 1% keeps 1% of errors. What would you set up instead to keep every
   failed request's trace, and what does it cost?
6. On GKE every log line from your service shows severity `DEFAULT`. Why, and how do you fix
   it?

<details>
<summary>Answers</summary>

1. So the same event has the same message everywhere: it can be counted, grouped and
   alerted on, and the fields can be filtered by type. Interpolated messages are unique per
   occurrence.
2. `WithAttrs` (or `WithGroup`) returns the inner handler instead of re-wrapping it, so any
   derived logger bypasses the wrapper.
3. Any of: the caller didn't inject (no header, or a client without the instrumented
   transport); it injected a context without the span (`context.Background()` in a
   goroutine); the callee didn't extract, or rejected a valid header (parsing bug); a proxy
   or queue in between dropped the header.
4. The client span the caller created for that outgoing call. If it is the server span, the
   callee's server span becomes a sibling of the client span rather than its child: the tree
   no longer shows which call led to which work, and the time spent on the network hop is
   invisible.
5. Tail sampling in a collector: buffer spans per trace, keep all traces with an error
   status or over the latency threshold plus a small share of the rest. It costs collector
   memory and needs all spans of a trace routed to the same collector instance.
6. Cloud Logging reads severity from the `severity` key; slog's JSON handler writes
   `level`. Rename the key with `ReplaceAttr` (and map the values to Cloud Logging's names),
   or configure the agent's parser.

</details>

## Further reading

- *Go for DevOps* (John Doak, David Justice): ch. 9 (structured logging, OpenTelemetry
  traces, correlating logs and traces).
- *Cloud Native DevOps with Kubernetes*, 2nd ed. (Domingus, Arundel): ch. 15 (logs,
  tracing, the observability pipeline).
- *Production Kubernetes* (Rosso et al.): ch. 9 (log shipping patterns, Fluent Bit,
  audit logs, Events, tracing platform components).
- Go: [log/slog](https://pkg.go.dev/log/slog), the
  [slog handler-writing guide](https://github.com/golang/example/blob/master/slog-handler-guide/README.md).
- [W3C Trace Context](https://www.w3.org/TR/trace-context/).
- OpenTelemetry: [context propagation](https://opentelemetry.io/docs/concepts/context-propagation/),
  [sampling](https://opentelemetry.io/docs/concepts/sampling/),
  [logs and trace correlation](https://opentelemetry.io/docs/concepts/signals/logs/),
  [tail sampling processor](https://github.com/open-telemetry/opentelemetry-collector-contrib/tree/main/processor/tailsamplingprocessor).
- Prometheus: [exemplars in the exposition format](https://prometheus.io/docs/specs/om/open_metrics_spec/#exemplars),
  [feature flags (exemplar storage)](https://prometheus.io/docs/prometheus/latest/feature_flags/).
- Kubernetes: [logging architecture](https://kubernetes.io/docs/concepts/cluster-administration/logging/).
  [Fluent Bit Kubernetes filter](https://docs.fluentbit.io/manual/pipeline/filters/kubernetes).
- Google Cloud: [structured logging special fields](https://cloud.google.com/logging/docs/structured-logging),
  [GKE logging](https://cloud.google.com/kubernetes-engine/docs/concepts/about-logs),
  [Log Router and exclusions](https://cloud.google.com/logging/docs/routing/overview),
  [Cloud Trace with OpenTelemetry](https://cloud.google.com/trace/docs/setup).
