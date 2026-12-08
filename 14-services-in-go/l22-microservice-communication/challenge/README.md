# l22 challenge: orders that survive a bad day

**Type:** build to a contract. **Time:** about 4 hours. **Needs:** Go 1.25+ (gcc for `-race`).
Standard library only.

The order service takes an order, authorizes the payment with an outside provider, and
tells the inventory service through the message broker, which reserves the stock. The
first version did it the obvious way, and the postmortem lists what that cost: orders
whose stock was never reserved (the publish failed after the order was saved); stock
reserved twice (the broker redelivered); cancelled orders that kept their stock (the
cancel arrived before the order); customers charged twice (a timed-out authorization was
retried); and, during the provider's outage, the order service sending it four times its
normal traffic. Rebuild both ends so that none of it can happen.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go run ./cmd/demo           # the whole flow, checked end to end (fails until you're done)
go run ./cmd/demo -chaos    # the same with every failure mode switched on
```

`work/` is a module, `example.com/orders`:

| Path | What it is |
|---|---|
| `sim/store` | an in-memory database with atomic transactions and injectable commit failures (each service has its own) |
| `sim/broker` | an at-least-once broker: failed and ambiguous publishes, redelivery, duplicates, reordering, concurrent handlers, a dead-letter list |
| `sim/payments` | a flaky payment provider over HTTP, honouring `Idempotency-Key` |
| `events.go` | the shared contract: topic, event format, the inventory tables |
| `orders.go`, `client.go` | the API you implement: **your work** |
| `cmd/demo` | wires it all together and checks the result |

Read the doc comments in `sim/` first: they say exactly how each simulator misbehaves.
`sim/` and `events.go` are part of the environment: don't change them (verify.sh checks).
Keep every exported name and signature in `orders.go` and `client.go`; add anything else.

## The contract

### PaymentsClient

`NewPaymentsClient(cfg)` returns an error unless `BaseURL` is absolute, `MaxAttempts >= 1`,
`BaseDelay > 0`, `MaxTokens > 0`, `TokenRatio > 0` and `Window >= 0`; and when
`Window > 0`, `1 <= MinRequests <= Window`, `0 < FailureRatio <= 1`, `OpenFor > 0` and
`HalfOpenProbes >= 1`. `Window == 0` disables the breaker. Nil `HTTPClient`: a client with
a 5 s timeout. Nil `Now`: `time.Now`. Safe for concurrent use.

`Authorize(ctx, orderID, amountCents)` POSTs `{"order_id": ..., "amount_cents": ...}` to
`BaseURL + "/authorize"`. Each call makes one or more **attempts**:

- **Outcome of an attempt.** 2xx: success, return nil. 402: the payment was declined;
  return an error wrapping `ErrDeclined`, no retry. Other 4xx: return an error, no retry.
  429, 5xx or a transport error: a **failure**, retried if allowed.
- **Idempotency.** Every attempt for the same order carries the same `Idempotency-Key`,
  derived from the order id, so a retry after a lost response can't authorize twice.
- **Retries.** At most `MaxAttempts` attempts per call, with exponential backoff and
  jitter between them (`BaseDelay` doubling; your choice of jitter). Waits honour `ctx`.
- **Retry budget** (one per client, shared by all calls). The client holds `tokens`,
  starting at `MaxTokens`. Every attempt that fails takes one token (not below 0); every
  attempt that succeeds adds `TokenRatio` (not above `MaxTokens`). A **retry** (any attempt
  after the first) is made only while `tokens > MaxTokens/2`; otherwise the call returns
  its last error. First attempts are never blocked by the budget.
- **Circuit breaker** (one per client), counting attempts:
  - *closed*: attempts go through. Remember the outcome of each (failure as above; any
    other outcome is a success), keeping only the last `Window`. After recording one, if at
    least `MinRequests` outcomes are remembered and the failed fraction is
    `>= FailureRatio`, open.
  - *open*: no attempt is sent; the call returns an error wrapping `ErrCircuitOpen` at once,
    including a call whose retries were under way. It stays open until `Now()` reaches
    the time it opened plus `OpenFor`.
  - *half-open* (from then on): at most `HalfOpenProbes` attempts are let through as
    probes, counting concurrent ones; any other attempt is refused with `ErrCircuitOpen`.
    When `HalfOpenProbes` probes have succeeded, close, with no remembered outcomes. If a
    probe fails, open again from that moment.
  - `State()` returns `"closed"`, `"open"` or `"half-open"`, using `Now()`.

### Service

The service owns the **orders database** passed to `NewService`. Its tables are yours to
design, including the outbox.

- `PlaceOrder(ctx, req)`:
  - `OrderID` empty, no items, an item with an empty SKU or `Qty <= 0`, or
    `AmountCents < 0`: an error wrapping `ErrInvalid`, and nothing else happens.
  - The order already exists: return it. No payment call, no event.
  - Otherwise authorize `AmountCents` for `OrderID`. On error, return an error that wraps
    it (so `errors.Is(err, ErrDeclined)` and `errors.Is(err, ErrCircuitOpen)` work) and store
    nothing.
  - Then store the order (status `placed`) **and** an `order.placed` event, schema 2, with
    `seq` 1 and the order's items, in **one transaction**. If the commit fails, return the
    error: neither exists. The caller retries with the same `OrderID`.
  - `PlaceOrder` must never need the broker: it works while the broker is down.
- `CancelOrder(ctx, id)`: unknown id: `ErrNotFound`. Placed: in one transaction, set the
  status to `cancelled` and add an `order.cancelled` event, schema 2, `seq` 2. Already
  cancelled: return it, no new event.
- `GetOrder(ctx, id)`: the order, or `ErrNotFound`.

### Relay

`RunOnce(ctx)` publishes the outbox's events to the broker, oldest first, as messages on
`TopicOrders` with `ID` = the event's `event_id`, `Key` = its order id, `Body` = the event's
JSON. An event leaves the outbox only after a successful `Publish`. On the first error
(publish, or the commit that marks an event sent), stop and return how many were marked
sent and the error; the rest wait for the next run. With nothing waiting: `0, nil`.
`Publish` may report an error for a message it did store: the event is then published
again later, so consumers see it twice. That is expected.

### Consumer

`NewConsumer(db)` gets the **inventory database**, which has the two tables declared in
`events.go`: `stock` (SKU to units on hand, decimal text) and `reservations` (order id to a
JSON array of the items reserved). You may add tables.

`Handle(ctx, msg)` applies one event:

- `order.placed`: reserve the order's items: subtract each item's quantity from `stock` and
  write the order's `reservations` row. Schema 1 events have no `items`: their single line
  is `sku` and `qty`. Unknown fields are ignored.
- `order.cancelled`: if the order has a reservation, give the stock back and delete the row.
- **Every event takes effect at most once**, whatever the broker does: duplicates,
  redeliveries, and two deliveries of the same message at the same moment.
- **Events take effect in `seq` order per order**, whatever order they arrive in: a
  cancellation that arrives before its order's `order.placed` means that order never holds
  stock, even after the late `order.placed` arrives.
- Return nil only when the event's effect (or the decision to ignore it) is committed. If
  the transaction fails, return the error so the broker redelivers.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS (about 10 seconds)
```

`verify.sh` checks that `sim/` and `events.go` are unchanged, builds, checks gofmt and go
vet, then adds its own tests as an external package and runs everything with `-race`. The
tests use the simulators and check outcomes only: request counts and authorizations at the
provider, every breaker transition (on a fake clock), the budget's arithmetic,
`PlaceOrder` with the broker down and with failed commits, the consumer against
duplicates, out-of-order and concurrent deliveries, and three end-to-end chaos runs where
stock, reservations and authorizations must come out exactly right.

And you can explain, without notes, why publishing the event straight after the database
commit (no outbox) can't be made safe by retrying.

## Rules

- No AI assistance. The tutorial, the `sim/` doc comments, `go doc` and the references
  in the tutorial's Further reading are yours.
- Write your own tests first; the starter has none. `cmd/demo -chaos` with a few seeds is a
  good second check. Note in `MY-NOTES.md` one bug your tests found and one only `verify.sh`
  found.
- Don't edit `verify.sh`, `starter/`, `sim/` or `events.go`.
