# l03 challenge: the trace that falls apart

**Type:** break/fix to a contract (Go, standard library only). **Time:** 60-90 minutes.

> **Ticket OBS-412:** During last night's incident we couldn't follow a single order. In the
> tracing UI, a request that enters through the gateway shows up as several unrelated
> traces: the gateway's spans in one, the orders service in another, each inventory call
> in its own. Calls from our partner API arrive with a `traceparent` header, but our traces
> never continue theirs. And the logs are no help: nothing on them says which request they
> belong to, and the inventory service's lines aren't even JSON.

Three services, one module. A request to the gateway fans out like this:

```
client ──GET /order?id=o-1&items=apple,pear──▶ gateway ──POST /orders──▶ orders ──POST /reserve (one per item, in parallel)──▶ inventory
```

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go build ./...
```

| Path | What it is |
|---|---|
| `cmd/gateway`, `cmd/orders`, `cmd/inventory` | the services; flags `-addr`, and `-orders` / `-inventory` for the downstream base URL |
| `internal/tracing` | a small tracer: spans, IDs, W3C `traceparent` propagation, server middleware, JSON-lines export to `$TRACE_FILE` |
| `internal/logging` | the shared `slog` logger constructor |

Run them by hand:

```bash
go build -o /tmp/l03/ ./cmd/...
export TRACE_FILE=/tmp/l03/spans.jsonl
/tmp/l03/inventory -addr 127.0.0.1:8082 & /tmp/l03/orders -addr 127.0.0.1:8081 & /tmp/l03/gateway -addr 127.0.0.1:8080 &
curl -s -H 'traceparent: 00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01' \
  'http://127.0.0.1:8080/order?id=o-1&items=apple,pear'
kill %1 %2 %3; jq -c '{service, name, kind, trace_id, span_id, parent_span_id}' /tmp/l03/spans.jsonl
```

## Contract

**Traces.** For every request to `GET /order`, all of these spans exist, all share one trace
ID, and nothing else is in that trace:

| Service | Span name | Kind | Parent |
|---|---|---|---|
| gateway | `GET /order` | server | the parent-id of a **valid** incoming `traceparent`; none otherwise |
| gateway | `call orders` | client | the gateway's `GET /order` span |
| orders | `POST /orders` | server | the gateway's `call orders` span |
| orders | `call inventory`, one per item | client | the orders `POST /orders` span |
| inventory | `POST /reserve`, one per item | server | one of the orders `call inventory` spans (each a different one) |

- With a valid incoming `traceparent`, the trace ID is the caller's. Without one, or with
  an invalid one (bad version `ff`, wrong length, an all-zero trace ID or parent ID), the
  gateway starts a new trace with a fresh, non-zero trace ID, and the request still
  succeeds.
- Concurrent requests never share or mix traces.
- Span names, kinds, attributes and the span file format stay as they are, and so does the
  HTTP behaviour of all three services.

**Logs.** Every line each service writes, to stdout or stderr, is one JSON object with
`level`, `msg` and `service` (the service's name). Every line written while handling a
request (that is, every line except `listening` and `shutting down`) also has `trace_id`
(32 lowercase hex) and `span_id` (16 lowercase hex) identifying a span **that service**
recorded in that request's trace. Each service writes at least one such line per request.

Standard library only; no new modules.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS (about 10 seconds)
```

`verify.sh` runs gofmt, go vet and your tests (with `-race` when available), builds the
three services, starts them with `TRACE_FILE` set, and sends ten orders: one with a valid
`traceparent`, one without, two with invalid headers, and six at the same time. After
SIGTERM it reads the span files and every captured log line and checks the tables above,
naming the first request, span or line that breaks the contract.

## Rules

- No AI assistance. `go doc log/slog`, the W3C Trace Context spec and the tutorial are
  your references.
- Before changing code, send a request with your own `traceparent` and write down, from
  the span file, where the trace breaks. Fix one break at a time and re-check.
- Don't edit `verify.sh` or `starter/`.
