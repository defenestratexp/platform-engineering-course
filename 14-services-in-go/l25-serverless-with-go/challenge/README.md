# l25 challenge: a push handler that is safe to scale to zero

**Type:** build to a contract (starting from a broken first version). **Time:** about 3
hours. **Needs:** Go 1.25+, Python 3 (for the cost check). Standard library only. Offline:
nothing here touches a cloud.

The orders team moved their event handler to Cloud Run behind a Pub/Sub push subscription
(and, for one consumer, an Eventarc trigger). Since then:

- p99 latency jumps to several seconds whenever traffic rises;
- finance reports orders missing from the records API, with no errors logged anywhere;
- one malformed message has been retried every few minutes for four days;
- the records API team sees a new TCP connection for every single record;
- every deploy shows a handful of failed deliveries;
- and nobody can say whether it would be cheaper on always-on instances.

`starter/cmd/server/main.go` is that first version. Make it meet the contract below, and
fill in the cost model.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go build ./cmd/server
```

`work/` is a module, `example.com/pushsvc`. `verify.sh` builds `./cmd/server`; organise the
code however you like.

## The contract: the server

**Configuration.** It listens on all interfaces on the port in `PORT` (8080 if unset). The
records API's base URL is in `DOWNSTREAM_URL` (no trailing slash).

**Start-up.** From exec to the first `2xx` for a valid payment message takes **under 1
second**. The fraud model is not fetched until the first refund needs it.

**Requests.** `POST /` only; any other method on `/`: `405`. Three request forms are
accepted:

1. **Plain Pub/Sub push**: `Content-Type: application/json`, no `ce-*` headers, the body is
   the push wrapper `{"message": {"data": "<base64>", "messageId": "...", ...},
   "subscription": "..."}`.
2. **Binary-mode CloudEvent** (Eventarc): the same body, plus headers `ce-specversion`,
   `ce-id`, `ce-source`, `ce-type`.
3. **Structured-mode CloudEvent**: `Content-Type: application/cloudevents+json`, and the
   body is a JSON object with `specversion`, `id`, `source`, `type` and `data`, where
   `data` is the push wrapper.

For CloudEvents, `specversion` must be `1.0`, `id` and `source` non-empty, and `type`
exactly `google.cloud.pubsub.topic.v1.messagePublished`.

The message `data`, base64-decoded, is a JSON order event:

```json
{"order_id": "o-1", "kind": "payment", "amount_cents": 1200}
```

`order_id` non-empty, `kind` `payment` or `refund`, `amount_cents` greater than 0.

**Poison: `400`, and nothing is sent downstream.** Any request that can never succeed: an
invalid CloudEvent, a body that isn't JSON, no `message`, no `messageId`, `data` that isn't
base64 or isn't a JSON order event, or an order event that breaks the rules above.

**Recording.** For a valid message, `POST {DOWNSTREAM_URL}/records` with header
`Idempotency-Key: <messageId>` and the JSON body

```json
{"message_id": "...", "order_id": "...", "kind": "...", "amount_cents": 1200, "flagged": false}
```

`flagged` is `false` for payments. For refunds it is `amount_cents > max_refund_cents`, from
the fraud model: `GET {DOWNSTREAM_URL}/model` returns `{"max_refund_cents": N}`. The model
is fetched **once** per process, on first use, and kept; a failed fetch is **not**
remembered (the next refund tries again). Many refunds arriving while it loads share one
fetch.

**Acknowledging.** Answer `2xx` **only after** the records API answered `2xx`. If it
answers anything else, can't be reached, or doesn't answer within **5 seconds**, or the
model can't be fetched: `5xx`, so Pub/Sub redelivers.

**Duplicates.** A message ID that was already recorded successfully: `2xx` without calling
the records API again. A message whose earlier attempt failed is processed again. While a
message ID is being processed, another delivery of the same ID must not call the records
API and must not answer `2xx` unless that processing succeeds (wait for it, or answer
`5xx`); never `4xx`. Remember at least the last 10,000 recorded IDs.

**Connections.** One HTTP client for the life of the process: 30 sequential messages may
open at most 2 new connections to the records API.

**Shutdown.** On SIGTERM: stop accepting new connections, let in-flight requests finish,
and exit with status **0** within **10 seconds**, even if a request is stuck on a downstream
that never answers.

## The contract: the cost model

Fill in `work/cost.json` from `pricing.json` and `traffic.json` in this directory. The
prices are made up for the exercise: don't look up real ones. Every value is checked
within 1%, except `faas_billed_ms_per_request` and `instances_needed`, which must be exact,
and `cheaper`.

| Field | Meaning |
|---|---|
| `faas_billed_ms_per_request` | the handler duration, rounded **up** to the billing granularity |
| `faas_monthly_usd` | per-request billing for a month: request fees plus `messages x billed seconds x memory_gb x price_per_gb_second` |
| `faas_monthly_usd_if_billed_per_ms` | the same with no rounding |
| `instances_needed` | always-on instances sized for the peak: Little's law (`peak rate x duration`), divided by the per-instance concurrency, rounded up |
| `always_on_monthly_usd` | those instances running every second of the month: vCPU and memory per second |
| `cheaper` | `"faas"` or `"always_on"` |
| `break_even_messages_per_month` | messages per month at which per-request billing would cost the same as the always-on fleet above |
| `pubsub_monthly_usd` | Pub/Sub throughput: every message is billed at least the minimum size, once when published and once per subscription delivery; 1 TiB is 2^40 bytes |

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS (about 25 seconds)
```

`verify.sh` builds your server, checks gofmt and go vet, then runs a harness: a fake records
API on 127.0.0.1 and your binary started three times. It measures the time from exec to
the first 2xx; sends valid and poison messages in all three forms; duplicates in sequence
and concurrently; downstream failures, a failure then a recovery, and a hang; counts new
TCP connections at the fake; checks the model is fetched only when it should be; and sends
SIGTERM with a slow request in flight and with a stuck one. It then recomputes the cost
model.

And you can explain, without notes, why answering before the work is done loses messages,
and why Pub/Sub's dead-letter policy, not the 400 itself, is what stops a poison message
being retried.

## Rules

- No AI assistance. The tutorial, `go doc` and the references in the tutorial's Further
  reading are yours.
- Write your own tests (an `httptest` fake downstream is a good start). Note in
  `MY-NOTES.md` one bug your tests found and one only `verify.sh` found.
- Don't edit `verify.sh`, `starter/`, `pricing.json` or `traffic.json`.
