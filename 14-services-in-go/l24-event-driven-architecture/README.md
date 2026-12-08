# l24 Event-driven architecture: events as the record, not just the message

By the end you can tell a command from a domain event from an integration event, choose
between event notification, event-carried state transfer and event sourcing for a given
problem, build an event-sourced aggregate with optimistic concurrency, keep a CQRS read
model correct when events arrive in per-key order but interleaved across keys, rebuild it
by replay, evolve stored events with upcasters, run an orchestrated saga whose
compensations still run when the caller has gone away, and document an asynchronous API
so other teams can use it without reading your code.

[l22](../l22-microservice-communication/) handled the plumbing between services: the
outbox, idempotent consumers, delivery guarantees and the basic saga idea. This lesson is
about the *design* on top of that plumbing: what an event should say, where the truth
lives, and how the read side, the history and the workflows stay correct over years of
schema changes and replays.

## Why it matters on a platform team

Platform teams run the brokers, the schema registries and the replay tooling, and they get
paged when a projection falls behind or a replay produces different numbers from
production. They also review designs: "this event leaks the producer's table layout", "this
consumer's checkpoint is wrong for a partitioned topic", "this saga has no compensation for
the step that charges money". Those reviews need the vocabulary and the failure modes in
this lesson.

## Concepts

### Three kinds of message, three kinds of event

A **message** is an envelope: a payload plus metadata (an ID, a type, a timestamp,
tracing headers). What the payload *means* decides how you treat it:

| Kind | Tense | Addressed to | Example | Who may refuse it |
|---|---|---|---|---|
| **Command** | imperative | one owner | `ReserveStock{order 42}` | the receiver (it can say no) |
| **Event** | past | whoever listens | `StockReserved{order 42}` | nobody: it already happened |
| **Query / reply** | question / answer | one owner / the asker | `GetBalance` / `Balance{…}` | the receiver |

An event is a fact. It is never edited or deleted, and two consumers that receive it can't
disagree about whether it happened, only about what to do next.

Events themselves come in three scopes, and mixing them up causes most of the coupling
problems in event-driven systems:

- **Domain events** stay inside one service (one *bounded context*: the part of the system
  that owns one model, such as "payments"). They are often dispatched in-process, can carry
  rich internal types, and can change freely because no one else sees them.
- **Event-sourced events** are the service's own storage (below). They live as long as the
  data, so they need versioning, but they are still private.
- **Integration events** cross service boundaries through a broker. They are a **public
  contract**: an unknown number of consumers, an unknown lifetime, versioning rules, and
  documentation. They should be designed as deliberately as a REST API: no internal IDs or
  table columns, nothing a consumer would have to call back to understand.

A common, healthy shape is a service that records domain events internally and has a small
translator that publishes a *curated* integration event for each one other teams need (via
the l22 outbox).

### Notification, state transfer, sourcing

"Event-driven" covers three patterns that solve different problems:

- **Event notification**: a thin event (`AccountUpdated{id: 7}`). Consumers that need
  detail call back to the producer. Small messages and a single source of truth, but the
  coupling is still there: the producer must serve the callbacks, at whatever rate
  consumers make them, and it must be up.
- **Event-carried state transfer (ECST)**: the event carries the state consumers need
  (`AccountUpdated{id: 7, owner: "Ana", currency: "EUR"}`), so each consumer keeps its own
  local copy and never calls back. The producer can be down; consumers keep working on the
  data they hold. The costs: bigger events, consumers that hold stale copies for a while,
  and a producer that has to decide what "the state consumers need" is. Include what you
  own and what consumers will plausibly need; don't re-publish data your service received
  from someone else (that turns you into an accidental source of truth for it).
- **Event sourcing**: the events *are* the storage. Instead of a row with a balance, the
  account is the list of everything that happened to it; the balance is computed. This is
  a storage decision inside one service, not a messaging pattern between services.

They compose: an event-sourced service can publish ECST integration events, translated
from its private events.

### Event sourcing, mechanically

Each **aggregate** (one consistency boundary: an account, an order) has a **stream**: an
ordered, append-only list of its events, numbered 1, 2, 3 (the stream **version**). To use
an aggregate:

1. **Load**: read its stream and **fold** the events, oldest first, into the current state.
   `apply(state, event) -> state` is the only place state changes.
2. **Decide**: run the command against that state. Validate, and produce new events (or an
   error). Deciding never mutates state directly.
3. **Append**: write the new events to the stream **if and only if the stream is still at
   the version you loaded**.

Step 3 is **optimistic concurrency control**. Two requests that both loaded version 5 both
try to append version 6; the store accepts the first and refuses the second with a
conflict, because its decision was based on state that is now out of date. The loser
reloads (now at version 6), decides again (perhaps now there isn't enough money), and
appends with expected version 6. No locks are held between load and append, which is why
it scales; the price is retries under contention on the same aggregate.

```go
// the core loop of a command, in outline
for attempt := 0; attempt < maxRetries; attempt++ {
	state, version := load(stream)           // fold the events
	newEvents, err := decide(state, cmd)     // may refuse: ErrInsufficientFunds
	if err != nil || len(newEvents) == 0 {
		return err
	}
	err = store.Append(stream, version, newEvents...)
	if !errors.Is(err, ErrConcurrency) {
		return err                           // nil, or a real failure
	}
	// someone else appended first: reload and decide again
}
```

In a relational store the check is usually a unique key on `(stream_id, version)`: the
second insert of version 6 violates it. EventStoreDB takes `expectedRevision` on append;
DynamoDB and Firestore do it with a conditional write or a transaction that checks the
version. A multi-event append must be atomic: all of its events land, contiguously, or none.

The payoffs: a complete audit history; the ability to answer questions nobody thought of
when the data was written ("how many accounts went negative for a day last March?"); new
read models built from old history; and debugging by replaying exactly what happened. The
costs: you can't query the store by anything but stream ID (so you need read models), every
event schema lives forever, and "delete this customer's data" needs a plan (crypto-shredding:
encrypt personal fields with a per-customer key, and delete the key).

**Snapshots** bound load time for long streams: store the folded state plus the version it
reflects every N events, and on load start from the latest snapshot and fold only the
events after it. A snapshot is a cache. Add one when load time is measured to be a
problem, version its format, and be able to throw them all away and rebuild.

**Idempotent commands** fit naturally: put the caller's operation ID in the event, and a
command whose operation ID is already in the stream is a success that appends nothing. The
check runs inside the same load-decide-append cycle, so two concurrent copies of the same
command can't both succeed: one appends, the other conflicts, reloads, finds the ID, and
returns success.

### CQRS and projections

**Command Query Responsibility Segregation (CQRS)** splits the model that *changes* data
from the model(s) that *answer questions*. With event sourcing it is almost mandatory: the
write side can only load a stream by ID, so every list, search, total or join comes from a
**read model** built by a **projection**: a consumer that applies events to query-shaped
tables ("balances by owner", "accounts per currency").

Projections have rules of their own:

- **They are eventually consistent.** A user who deposits and immediately lists their
  accounts may see the old balance. Answer **read-your-writes** needs explicitly: return the
  new state from the command, read that user's own aggregate from the write side, or have
  the command return the version it wrote and have the read side wait until it has applied
  that version.
- **They need a checkpoint**: how far they have got, so a restart resumes instead of
  starting over. The checkpoint is stored in the same transaction as the read model
  update, for the same reason as l22's processed-IDs table.
- **They must be idempotent and order-aware.** Which leads to the checkpoint's shape,
  below.
- **Side effects don't belong in projections.** A projection may run many times over the
  same history (rebuilds). Sending an email "when an account is opened" from a projection
  sends it again on every rebuild. Side effects go in a separate consumer (a **policy** or
  **process manager**) that only processes new events and records what it did.

### Ordering keys, partitions and consumer groups

No broker gives you global order at scale. What they give you is order **per key**:

- **Kafka** (and Google Cloud Managed Service for Apache Kafka, Amazon MSK) hashes the
  message key to a **partition**; a partition is consumed by one member of a **consumer
  group** at a time, in order. More partitions, more parallelism; order holds only within
  each.
- **Pub/Sub** delivers in publish order per **ordering key** when the subscription has
  message ordering enabled. Every **subscription** gets every message (it is the consumer
  group); the instances pulling from one subscription share the work.
- **SQS FIFO** orders per **message group ID**; **SNS FIFO** fans out to SQS FIFO queues
  keeping the same per-group order. Standard SQS and SNS give no order at all.

Use the aggregate ID as the key: one account's events stay in order, different accounts are
spread out. The consequence for consumers is the important part: **events of different keys
interleave arbitrarily**, and with several partitions consumed concurrently, the order
across keys differs from the order the store wrote them in.

That breaks a projection that keeps **one global checkpoint**. Say the store wrote
`acc-1 v1` (global position 10) then `acc-2 v1` (position 11). Partition B delivers
position 11 first; the projection records "done up to 11"; partition A then delivers
position 10, which looks old, and is skipped. The read model has silently lost an event.
A projection fed from partitions keeps **a checkpoint per key** (here, the last stream
version applied per account) or per partition (the offset), never one number across them.
Per key, the rules are simple:

| Incoming version vs last applied | Meaning | Action |
|---|---|---|
| `<= last` | duplicate (redelivery) | ignore, report success |
| `== last + 1` | next in order | apply, advance |
| `> last + 1` | a gap: something is missing | refuse, so it is redelivered later (or fetch the missing events from the store) |

A single global position *is* the right checkpoint when one reader reads the store's own
log in order (a catch-up subscription on the store, or one partition): that's what a
rebuild does.

### Replay and rebuilding read models

Because the events are the truth, a read model is disposable: delete it, replay every
event from position 0, and you get it back. That is how you fix a projection bug (fix the
code, rebuild), add a new read model over years of history, or move a read model to a new
database.

In production, a rebuild usually runs **side by side**: build the new read model into a new
table under a new projection name while the old one keeps serving; when the new one has
caught up to the head of the log, switch readers over and drop the old one. Rebuilding in
place leaves readers looking at a half-empty table for the duration.

A rebuild is only trustworthy if the projection is **deterministic**: the same events
produce the same read model, whatever order the partitions happened to deliver them in.
The test for that is the one this lesson's challenge uses: build the read model
incrementally under realistic delivery (per-key order, cross-key interleaving, duplicates,
concurrency) and compare it with a replay of the same store. They must be equal. Things
that break determinism: reading the wall clock or calling another service in `apply`,
depending on cross-key order, and map iteration order leaking into output (sort lists).

Brokers support replay too: Kafka consumers can reset their offsets; Pub/Sub can **seek** a
subscription to a timestamp or a **snapshot** if it retains acknowledged messages (bounded
by the retention you configure, at most 31 days for a topic). A broker's retention is not
an archive; the event store (or a copy of the topic in object storage) is.

### Evolving stored events: upcasting

l22 covered evolving events *in flight*: tolerant readers, versions in every event,
consumers before producers. Event sourcing adds a harder problem: events written years ago
by code that no longer exists are still read on every load and every replay. Options:

- **Weak schema**: read old events leniently (missing fields get defaults). Works for
  additive changes only.
- **Upcasting**: when an event is read, convert it from its stored version to the current
  one, in a chain (v1 to v2, v2 to v3), before any code sees it. Stored events are never
  touched. Application code only ever handles the latest version, and each upcaster is a
  small, pure, well-tested function.
- **Copy and transform**: migrate the whole store into a new store with converted events.
  Expensive and risky; reserved for big restructurings.

Upcasters are where subtle bugs hide, because they convert data nobody has looked at in
years. The classic one: v1 stored money as a decimal number of dollars, v2 as integer
cents. `int64(0.29 * 100)` is 28, because 0.29 has no exact binary representation and
`0.29 * 100` is 28.999999999999996. Converting money needs rounding to the nearest cent
(`math.Round`), and a test with awkward values (0.29, 0.57, 1.15, 4.35) proves it.
Defaults matter too: an upcaster that adds `currency` to old events must use what those
events *meant* ("every account was in dollars then"), not a sensible default for today.

An upcaster that meets a version it doesn't know (a future one, or a corrupt one) must fail
loudly, not guess. An event *type* it doesn't know is different: a newer producer may have
added it, and a tolerant reader skips it.

### Sagas, orchestrated, properly

l22 introduced sagas: a workflow across services as a sequence of local transactions, each
with a compensating action, run by **choreography** (each service reacts to the previous
one's events) or **orchestration** (one coordinator sends commands and decides what comes
next). This lesson builds the orchestrator, which raises design rules l22 only named:

- **Compensate the completed steps, newest first, and only those.** The step that failed
  didn't complete; its compensation must not run (refunding a debit that never happened
  creates money).
- **Order the steps by risk.** Put steps that are easy to undo first, and the step that
  can't be undone (sending money to an outside party, shipping) last: the **pivot**. Once
  the pivot succeeds the saga can only go forward; steps after it must be ones that will
  eventually succeed with retries.
- **Every action and compensation must be idempotent**, because the orchestrator retries
  and may crash and resume. Give each one a stable operation ID derived from the saga ID
  and the step (`transfer/t-81/debit`), not a random one per attempt.
- **Compensations must eventually succeed.** There is no compensation for a compensation.
  Retry them; if one keeps failing, **stop and raise it for a human** rather than carrying
  on with earlier compensations out of order (you'd be undoing step 1 while step 2 is still
  in effect). That terminal state ("failed, needs attention") must be visible.
- **Compensations run on a context of their own.** The request that started the saga may
  have been cancelled (the client hung up, the deadline passed). If the compensations use
  that request's `ctx`, every one of them fails immediately with `context canceled` and the
  system is left half-done. Go 1.21's `context.WithoutCancel(ctx)` keeps the values
  (trace IDs) and drops the cancellation; give compensations their own timeout on top.
- **A finished saga stays finished.** If a saga was compensated and the same saga ID is
  submitted again, re-running it would re-use operation IDs that were already applied and
  then undone, and produce nonsense (the debit is "already done", so it is skipped; the
  settlement then succeeds; money moves that was refunded). Record each saga's outcome
  and return it.
- **Persist the saga's state** after every step (current step, compensating or not,
  outcome). The orchestrator should be stateless between messages so that a restart, or a
  different replica, picks the saga up where it stopped. The saga's own log can itself be
  an event-sourced stream.
- **Isolation is gone.** Between steps, other requests see intermediate state (money
  debited but not yet credited). Model it honestly: a "pending" status, or **semantic
  locks** (a flag that makes other commands on the same aggregate wait or refuse until the
  saga finishes).

Workflow engines implement this for you: **Temporal**, **Google Cloud Workflows**, **AWS
Step Functions**. They persist state between steps, retry with backoff, and run
compensation paths you declare. You still have to supply idempotent steps and correct
compensations; the engine only makes the orchestration durable.

### The asynchronous API contract: AsyncAPI

A REST API has OpenAPI ([l20](../l20-rest-api-design/)); a set of channels and messages has
**AsyncAPI**. It documents which channels (topics) exist, which messages flow on each, who
sends and who receives, and the schema of every payload and header. Like OpenAPI, it can
be linted, diffed for breaking changes in CI, rendered as docs and used to generate code.
An AsyncAPI 3.0 document for this lesson's events might start like this:

```yaml
asyncapi: 3.0.0
info:
  title: Ledger account events
  version: 2.1.0
  description: Integration events published by the ledger service. Ordered per account.
channels:
  accountEvents:
    address: ledger.account-events.v2
    messages:
      moneyDeposited:
        $ref: '#/components/messages/MoneyDeposited'
operations:
  publishAccountEvents:
    action: send
    channel:
      $ref: '#/channels/accountEvents'
    messages:
      - $ref: '#/channels/accountEvents/messages/moneyDeposited'
components:
  messages:
    MoneyDeposited:
      name: money.deposited
      contentType: application/json
      headers:
        type: object
        required: [ordering_key]
        properties:
          ordering_key:
            type: string
            description: The account ID. Events with the same key arrive in order.
      payload:
        type: object
        required: [account_id, amount_cents, currency, occurred_at]
        properties:
          account_id: {type: string}
          amount_cents: {type: integer, minimum: 1}
          currency: {type: string, pattern: '^[A-Z]{3}$'}
          occurred_at: {type: string, format: date-time}
```

Note what the contract states beyond the payload: the ordering key and what it guarantees,
and a channel address that carries a major version (a breaking change gets a new channel,
published alongside the old one during the migration). Keep the document next to the
code, check every published message against it in tests, and fail CI on breaking changes,
the same discipline as OpenAPI and protobuf. **CloudEvents** (next lesson) standardises the
envelope (`id`, `source`, `type`, `time`) and is complementary: AsyncAPI describes the API,
CloudEvents the shape of each message's metadata.

## Try it

From the challenge (run `./setup.sh`, then `cd work`):

```bash
go run ./cmd/demo
```

Before you implement anything it prints `not implemented` for every step and ends with
`RESULT: unfinished`. Once your ledger works, it opens accounts, deposits twice with the same
operation ID (one takes effect), refuses an overdraft, runs three transfers (one succeeds,
one is compensated because the destination is closed, one is compensated because
settlement fails), appends an account written in schema 1, prints every account, and builds
the read model twice: incrementally and by replay. The last line must be
`RESULT: incremental == replay`.

Then work two cases by hand, before you write the projection:

1. The store wrote `acc-1 v1` (global 1), `acc-2 v1` (2), `acc-1 v2` (3), `acc-2 v2` (4).
   Partition A holds acc-1, partition B acc-2. B delivers both its events before A
   delivers anything. Which events does a projection with a single "highest global
   position seen" checkpoint lose? Which does a per-account checkpoint lose?
2. A transfer debits A, credits B, then settlement fails. List the calls the orchestrator
   makes, in order, and say which operation IDs end up in A's and B's streams.

## Common mistakes

- **Mutating state in the command method** instead of only in `apply`. Load and live
  commands then disagree, and the bug only shows on the next load.
- **Appending without the expected version** ("last write wins"). Two concurrent
  withdrawals both pass the balance check against the same state: overdraft.
- **Treating a version conflict as a failure** instead of reloading and deciding again:
  users see random errors under load.
- **Rewriting stored events** to fix a schema. History is now a lie, and any copy (backups,
  replicas, downstream archives) disagrees.
- **Truncating instead of rounding** when converting decimal money in an upcaster.
- **One global checkpoint for a partitioned feed**: events silently skipped.
- **Sending emails or calling APIs from a projection**: every rebuild repeats them.
- **Integration events that are your private events** (or your table rows) published as
  they are: every internal refactor becomes a breaking change for other teams.
- **Compensating the step that failed**, or compensating in the wrong order.
- **Compensations on the request's context**: a cancelled request leaves the saga
  half-undone.
- **Re-running a compensated saga ID**, which "skips" steps by operation ID and moves money
  that was refunded.

## AWS ↔ GCP

| Need | Google Cloud | AWS |
|---|---|---|
| Event stream with per-key order, consumer groups | Pub/Sub (ordering keys, subscriptions); Managed Service for Apache Kafka | Kinesis Data Streams; Amazon MSK; SQS FIFO (message group IDs) |
| Fan-out pub/sub | Pub/Sub topic with several subscriptions | SNS topic to SQS queues |
| Event routing by type and attributes | Eventarc | EventBridge |
| Replay | Pub/Sub seek to snapshot or timestamp (retained messages) | Kinesis from a sequence number or timestamp; EventBridge archive and replay |
| Schema registry | Pub/Sub schemas (Avro, protobuf) | EventBridge schema registry; Glue Schema Registry |
| Orchestrated sagas | Cloud Workflows | Step Functions |
| Event store with optimistic concurrency | Firestore or Spanner transactions on a version field | DynamoDB conditional writes (`attribute_not_exists` on the version key) |

## Check yourself

1. A service publishes `CustomerUpdated{id}` and three consumers immediately call
   `GET /customers/{id}`. During a sale the customer service falls over under the load.
   Which pattern is this, and what would you change?
2. Two requests load account `a1` at version 8 and each appends a withdrawal expecting
   version 8. What does the store do, and what must the losing request do next?
3. Why does event sourcing almost always come with CQRS, but CQRS not need event sourcing?
4. A v1 event stored `{"amount": 4.35}` in dollars. What does a naive upcaster to cents
   produce, and why?
5. A projection is fed from 8 partitions and stores "last global position processed".
   Describe how it loses events, and what it should store instead.
6. A saga's third step fails, and the compensation of the second step keeps failing. What
   should the orchestrator do about the first step, and why?

<details>
<summary>Answers</summary>

1. Event notification: thin events with callbacks, so the producer still carries every
   consumer's read load at exactly the moment it is busiest. Move to event-carried state
   transfer: put the fields consumers need in the event so they keep local copies and stop
   calling back.
2. It accepts the first append (version 9) and refuses the second with a concurrency
   conflict, appending nothing. The losing request reloads (now version 9, lower balance),
   runs its decision again (which may now refuse for insufficient funds), and appends
   expecting version 9.
3. An event store can only load a stream by ID, so any list, search or total needs a
   separate read model built from the events: that is CQRS. CQRS on its own only separates
   the write model from read models; the write side can be an ordinary table.
4. `int64(4.35 * 100)` is 434: 4.35 isn't exactly representable in binary floating point,
   so the product is 434.99999999999994 and the conversion truncates. Round to the nearest
   cent.
5. Partitions are consumed concurrently, so a higher global position from one partition
   can be processed before a lower one from another; the lower one then looks already
   processed and is skipped. Store the last version applied per stream (or the offset per
   partition), and apply the "duplicate / next / gap" rule per stream.
6. Stop, leave step 1 in effect, mark the saga as failed and alert a human. Undoing step 1
   while step 2 is still in effect produces a state that no sequence of the business's
   operations could have produced (and may be worse than leaving it, for example money
   refunded to A while still credited to B).

</details>

## Further reading

- *Event-Driven Architecture in Golang* (Michael Stack): ch 1 (notification, state
  transfer and sourcing; message queues, streams and stores), ch 2 (bounded contexts,
  CQRS), ch 4 (domain, event-sourced and integration events), ch 5 (event sourcing,
  optimistic concurrency on stream version, snapshots, read models), ch 6 (integration
  events as a contract, ordering with partitions, consumer groups), ch 7 (event-carried
  state transfer, AsyncAPI), ch 8 (orchestrated and choreographed sagas, compensations),
  ch 9 (transactional messaging, inbox and outbox), ch 10 (testing event-driven code).
- [AsyncAPI 3.0 specification](https://www.asyncapi.com/docs/reference/specification/v3.0.0)
- [CloudEvents specification](https://github.com/cloudevents/spec)
- Martin Fowler, [What do you mean by "Event-Driven"?](https://martinfowler.com/articles/201701-event-driven.html)
  and [CQRS](https://martinfowler.com/bliki/CQRS.html).
- Greg Young, *Versioning in an Event Sourced System* (Leanpub): upcasting, weak schema,
  copy-transform.
- Google Cloud: [Pub/Sub ordering keys](https://cloud.google.com/pubsub/docs/ordering),
  [replay with seek](https://cloud.google.com/pubsub/docs/replay-overview),
  [Workflows](https://cloud.google.com/workflows/docs/overview).
- AWS: [SQS FIFO message groups](https://docs.aws.amazon.com/AWSSimpleQueueService/latest/SQSDeveloperGuide/FIFO-queues.html),
  [Step Functions](https://docs.aws.amazon.com/step-functions/latest/dg/welcome.html).
- [context.WithoutCancel](https://pkg.go.dev/context#WithoutCancel).
