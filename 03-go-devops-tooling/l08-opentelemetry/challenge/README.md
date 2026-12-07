# l08 challenge: one request, one trace

**Type:** build to a contract (instrument an existing program). **Time:** 90-120 minutes.

The shop has two services. `frontend` serves `GET /checkout?sku=...&qty=...` and calls
`inventory` (`POST /reserve`) to reserve stock; `inventory` answers 409 when there isn't
enough. Last week checkouts got slow and nobody could tell which service was to blame:
neither emits any telemetry. Instrument both with OpenTelemetry so that every checkout
produces **one connected trace** across both services, and the frontend counts checkouts
by outcome.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go build ./...
```

`work/` is a module, `example.com/shop`:

| Path | What it is |
|---|---|
| `cmd/frontend/main.go` | the frontend: flags `-addr` (listen) and `-inventory` (base URL) |
| `cmd/inventory/main.go` | the inventory: flag `-addr`; stock `ABC-123`: 100, `XYZ-999`: 5 |
| `internal/telemetry/telemetry.go` | `Setup`, called by both, currently a no-op |
| `internal/telemetry/deps.go` | blank imports that keep the vendored packages in the build; leave it |
| `vendor/` | OpenTelemetry Go v1.46.0 and `otelhttp` v0.71.0, so everything builds offline |

Both services already shut down cleanly on SIGTERM and call the function `Setup` returns.
Run them locally like this:

```bash
go build -o /tmp/inventory ./cmd/inventory && go build -o /tmp/frontend ./cmd/frontend
/tmp/inventory -addr 127.0.0.1:8081 &
/tmp/frontend -addr 127.0.0.1:8080 -inventory http://127.0.0.1:8081 &
curl -s 'http://127.0.0.1:8080/checkout?sku=ABC-123&qty=2'
kill %1 %2
```

You may use any package in `vendor/` (the OTel API and SDK, the stdout exporters,
`otelhttp`, `semconv/v1.43.0`) and the standard library.

## Contract

### Export

- Each service writes its spans with the OpenTelemetry **stdout trace exporter**
  (`stdouttrace`) to the file named by the environment variable `SHOP_TRACES_FILE`, and its
  metrics with the **stdout metric exporter** (`stdoutmetric`) to the file named by
  `SHOP_METRICS_FILE` (append to the file; when a variable is unset, use stdout).
- Each service's resource has `service.name` set to `frontend` or `inventory`.
- Everything buffered is flushed when the service gets SIGTERM, before it exits.
- The HTTP behaviour of both services stays exactly as it is.

### Propagation and sampling

- Trace context arrives and leaves in **W3C Trace Context** headers (`traceparent`).
- Sampling is **parent-based**: when the incoming `traceparent` says sampled (`-01`), record
  the trace; when it says not sampled (`-00`), record **nothing** for it, in either service;
  with no incoming `traceparent`, start a new trace and record it.

### Spans, for every recorded checkout

| Service | Span | Kind | Parent | Must have |
|---|---|---|---|---|
| frontend | `GET /checkout` | server | the span in the incoming `traceparent` (none if there wasn't one) | |
| frontend | `reserve-stock` | internal | the `GET /checkout` span | attributes `shop.sku` (string) and `shop.quantity` (int) |
| frontend | any name | client | the `reserve-stock` span | it is the HTTP call to the inventory |
| inventory | `POST /reserve` | server | the frontend's client span | attribute `shop.sku` (string) |

When the inventory answers 409 (out of stock), `reserve-stock` has status **Error** and an
event named `out_of_stock`. On success its status is not Error. All spans of one checkout
share the trace ID: the incoming one, or a new one.

### Metric

The frontend has a counter named `shop.checkout.requests` with an attribute `outcome`:
`ok` for a 200, `out_of_stock` for a 409 (other values for other results are up to you).
**Every** checkout is counted, whether or not its trace was sampled.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS (takes about 10 seconds)
```

`verify.sh` builds both services offline from your `work/` (with `vendor/`), runs gofmt,
go vet and your tests with `-race`, starts both services on free ports with the two
environment variables set, and sends six checkouts: sampled ones with known `traceparent`
headers, an out-of-stock one, an unsampled one, and one with no `traceparent` at all. Then
it sends SIGTERM to both, reads the four files, and checks every row of the tables above:
names, kinds, parent span IDs across the HTTP hop, attributes and their types, status,
events, that the unsampled trace left no spans, and the counter's final values.

## Rules

- No AI assistance. `go doc` on the vendored packages (for example
  `go doc go.opentelemetry.io/otel/sdk/trace.NewTracerProvider`), the tutorial and the
  OpenTelemetry Go docs are your references.
- Before running `verify.sh`, send a request with your own `traceparent` using `curl -H`,
  and find your trace ID in both services' output by hand. Record what you saw in
  `MY-NOTES.md`.
- Don't edit `verify.sh`, `starter/`, or `internal/telemetry/deps.go`.
