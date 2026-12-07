# l08 OpenTelemetry in Go: traces, metrics, and context that crosses the wire

By the end you can explain what traces, metrics and logs are each for, set up the
OpenTelemetry SDK in a Go service (resource, exporter, tracer and meter providers, clean
shutdown), propagate trace context across an HTTP call with the W3C `traceparent` header,
add spans with attributes, events and status, record metrics with sensible attributes,
and choose a sampling strategy.

## Why it matters on a platform team

With hundreds of services, "the checkout is slow" is not one service's problem; it's a
path through ten of them. A trace shows that path, which hop took the time and which one
failed. Metrics tell you *that* something is wrong across all requests; traces tell you
*where* for one request; logs tell you *what* happened at a point. Platform teams usually
own the plumbing (collectors, backends, the shared instrumentation library, the sampling
policy), so you need to know how it works inside a service, not only on a dashboard.

## Concepts

### Three signals

- **Metrics**: numbers aggregated over time. Request counts, error counts, latency
  histograms, queue depth. Cheap to store, great for dashboards and alerts, but they lose
  the individual request.
- **Traces**: the path of **one** request through the system, as a tree of **spans**. Each
  span is a timed unit of work (a handler, a database query, an outgoing call) with a
  name, start and end time, a parent, **attributes** (key/value facts), **events**
  (timestamped points inside the span) and a **status**.
- **Logs**: discrete events with context. Most useful when they carry the trace ID, so you
  can jump from a log line to the trace it belongs to.

**Correlation** is the point of collecting all three with one toolkit: the same trace ID
on a span, a log line, and a metric exemplar (below) ties them together.

### OpenTelemetry's parts

OpenTelemetry (OTel) is a vendor-neutral standard and set of libraries. You instrument
once and choose or change backends (Jaeger, Tempo, Prometheus, Cloud Trace, X-Ray, a SaaS
vendor) without touching application code.

- **API** (`go.opentelemetry.io/otel`, `.../otel/trace`, `.../otel/metric`): what your code
  calls. Libraries depend only on the API. With no SDK installed, every call is a cheap
  no-op.
- **SDK** (`go.opentelemetry.io/otel/sdk/...`): the implementation the *application*
  installs at startup: sampling, batching, exporting.
- **Exporters** send data somewhere: OTLP (the OpenTelemetry Protocol, over gRPC port 4317
  or HTTP port 4318) to a collector, or the **stdout** exporters that write JSON, which are
  ideal for learning and tests.
- **Instrumentation libraries** such as `otelhttp` (in `go.opentelemetry.io/contrib`)
  create spans and metrics for common packages so you don't have to.
- The **Collector** is a separate binary that receives telemetry, processes it (batching,
  filtering, redaction, tail sampling) and exports it to backends. It usually runs as an
  **agent** on every node (a DaemonSet), a central **gateway**, or both.

### Setting up the SDK

Order matters, and so does shutdown:

```go
func setupTelemetry(ctx context.Context, service string) (func(context.Context) error, error) {
	// 1. A resource: who is producing this telemetry.
	res, err := resource.New(ctx, resource.WithAttributes(semconv.ServiceName(service)))
	if err != nil {
		return nil, err
	}
	// 2. Exporters: where it goes. (otlptracegrpc.New(ctx) in production.)
	texp, err := stdouttrace.New(stdouttrace.WithWriter(os.Stdout))
	if err != nil {
		return nil, err
	}
	mexp, err := stdoutmetric.New()
	if err != nil {
		return nil, err
	}
	// 3. Providers: the SDK objects that create tracers and meters.
	tp := sdktrace.NewTracerProvider(
		sdktrace.WithResource(res),
		sdktrace.WithBatcher(texp), // buffer spans, export in batches off the request path
		sdktrace.WithSampler(sdktrace.ParentBased(sdktrace.TraceIDRatioBased(0.1))),
	)
	mp := sdkmetric.NewMeterProvider(
		sdkmetric.WithResource(res),
		sdkmetric.WithReader(sdkmetric.NewPeriodicReader(mexp)), // collect and export every 60s by default
	)
	// 4. Install them globally, with a propagator (the default propagator does nothing).
	otel.SetTracerProvider(tp)
	otel.SetMeterProvider(mp)
	otel.SetTextMapPropagator(propagation.NewCompositeTextMapPropagator(
		propagation.TraceContext{}, propagation.Baggage{}))
	// 5. Hand back a shutdown that flushes whatever is still buffered.
	return func(ctx context.Context) error {
		return errors.Join(tp.Shutdown(ctx), mp.Shutdown(ctx))
	}, nil
}
```

- `semconv` is the generated package of **semantic conventions**: the standard attribute
  names (`service.name`, `http.request.method`, `http.route` ...) that backends
  understand. Import the version your SDK uses (`go.opentelemetry.io/otel/semconv/v1.43.0`
  for SDK v1.46). Plain `attribute.String("service.name", ...)` works too.
- `OTEL_SERVICE_NAME`, `OTEL_RESOURCE_ATTRIBUTES` and `OTEL_EXPORTER_OTLP_ENDPOINT` are
  standard environment variables; `resource.WithFromEnv()` and the OTLP exporters read
  them.
- **Call the shutdown function on exit**, after your HTTP server has drained. The batcher
  and the periodic reader hold data in memory; a process that exits without flushing loses
  the last few seconds, which are often the interesting ones.
- Telemetry must never take the service down. Don't make startup wait for the collector to
  be reachable, and let exporters drop data rather than block requests.

### Spans: start, end, describe

```go
var tracer = otel.Tracer("example.com/payments") // name it after your package

func charge(ctx context.Context, orderID string, cents int64) error {
	ctx, span := tracer.Start(ctx, "charge-card",
		trace.WithAttributes(attribute.String("payments.order_id", orderID), attribute.Int64("payments.cents", cents)))
	defer span.End()

	if err := callBank(ctx, cents); err != nil { // pass ctx on: child spans hang off this one
		span.RecordError(err)                 // an event named "exception" with the error text
		span.SetStatus(codes.Error, "bank declined")
		return err
	}
	span.AddEvent("bank approved")
	return nil
}
```

- `Start` returns a new **context** containing the span. Everything that should be a child
  must receive that `ctx`. Passing the old one (or `context.Background()`) creates a
  disconnected span or a new trace.
- Always `End` the span (usually `defer span.End()`); an unended span is never exported.
- `trace.SpanFromContext(ctx)` gets the current span, for adding attributes from deeper
  code without starting a new one.
- **Span kind** says what role the span plays: `Server` (handling an incoming request),
  `Client` (making an outgoing one), `Internal` (the default, work inside a process),
  `Producer`/`Consumer` (messaging).
- **Status** is `Unset` by default, `Error` when the operation failed, `Ok` only if you
  want to override everything. An HTTP server span is an error for 5xx, not for 4xx: a
  404 is the server working correctly.
- Name spans for the **kind** of operation (`GET /orders/{id}`, `charge-card`), not the
  instance (`GET /orders/7781`); the specifics go in attributes.

### Context propagation across HTTP

Inside one process, the trace travels in the `context.Context`. Between processes it
travels in **headers**. The W3C Trace Context standard defines `traceparent`:

```
traceparent: 00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01
             │  │                                │                └ flags: 01 = sampled
             │  │                                └ parent span ID (8 bytes, hex)
             │  └ trace ID (16 bytes, hex)
             └ version
```

The caller **injects** its current span into the outgoing headers; the callee **extracts**
it and starts its server span as a child. With `otelhttp` both sides are one line each:

```go
// server: extracts traceparent and starts a server span around the handler
mux.Handle("GET /orders/{id}", otelhttp.NewHandler(http.HandlerFunc(getOrder), "GET /orders/{id}"))

// client: injects the span from the request's context into the headers
client := &http.Client{Transport: otelhttp.NewTransport(http.DefaultTransport), Timeout: 5 * time.Second}
req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil) // ctx carries the span
```

The three classic reasons a trace comes out in pieces:

1. **No propagator installed.** The global default is a no-op: nothing is injected or
   extracted. `otel.SetTextMapPropagator(propagation.TraceContext{})`.
2. **The client isn't instrumented**, so nothing writes the header.
3. **The context is dropped**: `http.NewRequest` (no context), `context.Background()` in
   the middle of a call chain, or a goroutine started without passing `ctx`.

**Baggage** is a second header (`baggage`) for propagating your own key/values (a tenant
ID) along the whole request. Everything in it is sent to every downstream service, so
never put secrets there.

### Metrics: instruments and attributes

```go
meter := otel.Meter("example.com/payments")
charges, err := meter.Int64Counter("payments.charges",
	metric.WithDescription("Card charges by result"), metric.WithUnit("{charge}"))
latency, err := meter.Float64Histogram("payments.charge.duration", metric.WithUnit("s"))

charges.Add(ctx, 1, metric.WithAttributes(attribute.String("result", "declined")))
latency.Record(ctx, time.Since(start).Seconds())
```

| Instrument | Use for |
|---|---|
| Counter | things that only go up: requests, errors, bytes sent |
| UpDownCounter | things that go up and down that you change: items in a queue, open connections |
| Histogram | distributions: latency, request size (gives you percentiles) |
| Observable gauge/counter | values you *read* when collected, via a callback: memory in use, temperature |

Create instruments once (at startup), then record many times. **Attributes on metrics are
dimensions**: each distinct combination is a separate time series. `result` with three
values is fine; a user ID, request ID or raw URL creates millions of series and a large
bill. High-cardinality detail belongs on spans and logs.

Units follow UCUM (`s`, `By`, `{request}`); current conventions measure durations in
**seconds**.

Metric data points can carry **exemplars**: a sample measurement together with the trace
and span ID that produced it. In a backend that supports them, you click from a latency
spike on a graph to an actual slow trace. The Go SDK records exemplars by default when a
sampled span is in the context you pass to `Add` or `Record`, which is one more reason to
pass the request's `ctx`.

### Sampling

Recording every span of every request is expensive at scale. A **sampler** decides, when a
trace starts, whether to record it:

- `AlwaysSample()` / `NeverSample()`: for development and tests, or to switch off.
- `TraceIDRatioBased(0.1)`: keep about 10% of traces, decided from the trace ID, so every
  service makes the same decision for the same trace.
- `ParentBased(root)`: if the incoming request carries a decision (the `01`/`00` flag in
  `traceparent`), follow it; otherwise use `root`. This is what you want in almost every
  service; otherwise each hop decides independently and you get traces with holes.

This is **head sampling**: the decision is made at the start, before anyone knows whether
the request will be slow or fail. **Tail sampling** (in the Collector, after the whole
trace has arrived) can keep all errors and slow requests and a fraction of the rest.
Metrics are not sampled: count every request, whether its trace was kept or not.

### Logs with trace context

You don't need an OTel logging pipeline to get correlation. Add the IDs to your structured
logs:

```go
sc := trace.SpanContextFromContext(ctx)
logger.InfoContext(ctx, "charge declined",
	"trace_id", sc.TraceID().String(), "span_id", sc.SpanID().String()) // full lowercase hex
```

Log the IDs exactly as `String()` returns them (32 and 16 hex characters). Truncating or
converting them breaks the link to the trace. There's also an OTel logs API and a bridge
for `log/slog` (`go.opentelemetry.io/contrib/bridges/otelslog`) when you want logs to go
through the same exporters.

## AWS ↔ GCP

| | AWS | Google Cloud |
|---|---|---|
| traces backend | AWS X-Ray (accepts OTLP via the ADOT collector or the CloudWatch agent) | Cloud Trace (accepts OTLP via the collector) |
| metrics | CloudWatch; Amazon Managed Service for Prometheus | Cloud Monitoring; Google Cloud Managed Service for Prometheus |
| collector distribution | AWS Distro for OpenTelemetry (ADOT) | Google-built OpenTelemetry Collector; GKE managed OTel collection |
| logs ↔ traces | CloudWatch Logs with trace IDs in the log record | Cloud Logging links a line to a trace via `logging.googleapis.com/trace` and `spanId` fields |

The application code is the same on both: OTel API calls, OTLP to a collector. Only the
collector's exporters change.

## Try it

One program with a parent span, two children (one failing), a counter, and the
`traceparent` it would send to the next service. It downloads the OTel modules on the
first run, so it needs network:

```bash
mkdir -p /tmp/oteltry && cd /tmp/oteltry && go mod init example.com/oteltry
cat > main.go <<'GO'
package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net/http"
	"os"

	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/attribute"
	"go.opentelemetry.io/otel/codes"
	"go.opentelemetry.io/otel/exporters/stdout/stdoutmetric"
	"go.opentelemetry.io/otel/exporters/stdout/stdouttrace"
	"go.opentelemetry.io/otel/metric"
	"go.opentelemetry.io/otel/propagation"
	sdkmetric "go.opentelemetry.io/otel/sdk/metric"
	"go.opentelemetry.io/otel/sdk/resource"
	sdktrace "go.opentelemetry.io/otel/sdk/trace"
	"go.opentelemetry.io/otel/trace"
)

func main() {
	ctx := context.Background()
	res, err := resource.New(ctx, resource.WithAttributes(attribute.String("service.name", "otel-try")))
	if err != nil {
		log.Fatal(err)
	}
	texp, err := stdouttrace.New(stdouttrace.WithPrettyPrint())
	if err != nil {
		log.Fatal(err)
	}
	mexp, err := stdoutmetric.New(stdoutmetric.WithWriter(os.Stderr))
	if err != nil {
		log.Fatal(err)
	}
	tp := sdktrace.NewTracerProvider(sdktrace.WithResource(res), sdktrace.WithBatcher(texp))
	mp := sdkmetric.NewMeterProvider(sdkmetric.WithResource(res), sdkmetric.WithReader(sdkmetric.NewPeriodicReader(mexp)))
	otel.SetTracerProvider(tp)
	otel.SetMeterProvider(mp)
	otel.SetTextMapPropagator(propagation.TraceContext{})
	defer func() {
		if err := errors.Join(tp.Shutdown(ctx), mp.Shutdown(ctx)); err != nil {
			log.Print(err)
		}
	}()

	tracer := otel.Tracer("example.com/otel-try")
	jobs, err := otel.Meter("example.com/otel-try").Int64Counter("try.jobs", metric.WithUnit("{job}"))
	if err != nil {
		log.Fatal(err)
	}

	ctx, parent := tracer.Start(ctx, "deploy", trace.WithAttributes(attribute.String("deploy.service", "payments")))
	for _, region := range []string{"us-east1", "europe-west1"} {
		_, child := tracer.Start(ctx, "deploy-region", trace.WithAttributes(attribute.String("deploy.region", region)))
		if region == "europe-west1" {
			child.AddEvent("health check failed", trace.WithAttributes(attribute.Int("http.status", 503)))
			child.SetStatus(codes.Error, "unhealthy after rollout")
		}
		jobs.Add(ctx, 1, metric.WithAttributes(attribute.String("deploy.region", region)))
		child.End()
	}

	// What an instrumented HTTP client would send to the next service:
	h := http.Header{}
	otel.GetTextMapPropagator().Inject(ctx, propagation.HeaderCarrier(h))
	fmt.Fprintln(os.Stderr, "traceparent:", h.Get("traceparent"))
	parent.End()
}
GO
go get go.opentelemetry.io/otel@v1.46.0 go.opentelemetry.io/otel/sdk@v1.46.0 \
  go.opentelemetry.io/otel/sdk/metric@v1.46.0 \
  go.opentelemetry.io/otel/exporters/stdout/stdouttrace@v1.46.0 \
  go.opentelemetry.io/otel/exporters/stdout/stdoutmetric@v1.46.0
go mod tidy
go run . 2>metrics.json
```

Stdout shows three spans as indented JSON, children first (each is exported when it
ends). Check that:

1. All three share one `TraceID`, and both `deploy-region` spans have the `deploy` span's
   `SpanID` as their `Parent.SpanID`. The root's parent is `0000000000000000`.
2. The `europe-west1` child has `"Code": "Error"` and a `health check failed` event.
3. `metrics.json` starts with the `traceparent:` line: trace ID and the `deploy` span ID.
   Then the `try.jobs` counter, one data point per region, each with an `Exemplars` entry
   pointing at a span.

Then break it on purpose:

4. Start the children with `context.Background()` instead of `ctx`. How many traces now?
5. Delete the `tp.Shutdown` call (keep `mp.Shutdown`). What gets printed?
6. Remove `SetTextMapPropagator` and look at the `traceparent` line.

`rm -rf /tmp/oteltry` when done.

## Common mistakes

- **No propagator**, an **uninstrumented client**, or a **dropped context**: one request
  shows up as several unrelated traces.
- **Never calling shutdown**: the last batch of spans and the final metric export are lost
  on exit.
- **Forgetting `span.End()`**: the span is never exported, and its children look orphaned.
- **Each service sampling on its own** instead of `ParentBased`: traces with missing hops.
- **High-cardinality metric attributes** (user IDs, full URLs): millions of time series.
- **Span names with IDs in them** (`GET /orders/7781`): every span is its own "operation"
  in the backend.
- **Marking 4xx as errors on server spans**: error rates that mean nothing.
- **Blocking startup on the collector**: telemetry becomes a reason the service won't start.
- **Copying old examples**: OTel Go's metrics API changed completely before 1.0, and the
  collector's `jaeger` and `logging` exporters were replaced by `otlp` and `debug`. Check
  the version of any snippet you copy.

## Check yourself

1. What is the difference between the OTel API and the SDK, and which one should a shared
   library import?
2. A request goes frontend → inventory, but the backend shows two separate traces. Name
   three possible causes.
3. Decode `00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-00`. What should a
   service with a `ParentBased` sampler do with it?
4. Why must a service call the tracer provider's `Shutdown` on exit?
5. You want error rate per HTTP route and per customer. Which goes on the metric and which
   on the span?
6. What is an exemplar, and what has to be true for one to be recorded?

<details>
<summary>Answers</summary>

1. The API is the interface code calls (tracers, spans, meters); the SDK implements it
   (sampling, batching, exporting) and is installed once by the application. Libraries
   import only the API, so the application decides what happens to the data, and with no
   SDK installed the calls are no-ops.
2. No propagator set (default no-op); the frontend's HTTP client isn't instrumented (plain
   transport); the request was built without the span's context (`http.NewRequest`, or
   `context.Background()`); or the inventory's handler isn't wrapped, so nothing extracts
   the header.
3. Version 00, trace ID `4bf9...4736`, parent span ID `00f067aa0ba902b7`, flags `00`: the
   caller did **not** sample it. A `ParentBased` service records nothing for it (it still
   propagates the context and still counts the request in its metrics).
4. Spans are batched and metrics are collected periodically; `Shutdown` flushes what's
   buffered. Without it the last spans and the final metric values never leave the process.
5. Route on the metric (a small, fixed set of values). Customer on the span (and logs):
   as a metric attribute it would create one time series per customer.
6. A sample measurement attached to a metric data point, with the trace and span ID of the
   request that produced it. The measurement must be recorded with a context that holds a
   sampled span (and exemplars must not be turned off).

</details>

## Further reading

- *Go for DevOps* (John Doak, David Justice): ch. 9 (observability with OpenTelemetry).
  Its metrics code uses a pre-1.0 API that no longer exists; use the current API shown
  here.
- *Learning Go*, 2nd ed. (Jon Bodner): ch. 14 (the context, which carries spans in-process).
- OpenTelemetry docs: [Go getting started](https://opentelemetry.io/docs/languages/go/getting-started/),
  [instrumentation](https://opentelemetry.io/docs/languages/go/instrumentation/),
  [sampling](https://opentelemetry.io/docs/concepts/sampling/),
  [context propagation](https://opentelemetry.io/docs/concepts/context-propagation/),
  [semantic conventions](https://opentelemetry.io/docs/specs/semconv/),
  [the Collector](https://opentelemetry.io/docs/collector/).
- [W3C Trace Context](https://www.w3.org/TR/trace-context/) (the `traceparent` header).
- Package docs: [otel](https://pkg.go.dev/go.opentelemetry.io/otel),
  [sdk/trace](https://pkg.go.dev/go.opentelemetry.io/otel/sdk/trace),
  [sdk/metric](https://pkg.go.dev/go.opentelemetry.io/otel/sdk/metric),
  [otelhttp](https://pkg.go.dev/go.opentelemetry.io/contrib/instrumentation/net/http/otelhttp),
  [stdouttrace](https://pkg.go.dev/go.opentelemetry.io/otel/exporters/stdout/stdouttrace).
