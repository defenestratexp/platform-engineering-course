# l22 Microservice communication: calls, events, and the failures between them

By the end you can choose between a synchronous call and an event for a given interaction,
explain how services find each other, cap the extra load retries create with a retry
budget, isolate failures with breakers and bulkheads, publish events reliably with an
outbox, consume them exactly once in effect, run a multi-service workflow as a saga, evolve
an event schema during a rolling update, and push back on a producer that is too fast.

## Why it matters on a platform team

Most production incidents in a microservice system happen *between* services: a retry storm
that turns a slow dependency into an outage, a consumer that processed a message twice and
double-charged, an event lost between a database commit and a publish, a new event field
that crashed the old consumers mid-rollout. Platform teams own the shared pieces where
these are prevented (client libraries, mesh retry policy, the broker, the outbox relay,
schema registries) and review the services that use them. You need to recognise each
failure from its symptoms and know which pattern removes it.

## Concepts

### Synchronous or asynchronous?

A **synchronous** call (HTTP, gRPC) means the caller waits for the answer. It's simple to
write and to debug, and the caller learns the result at once. But it couples the two
services in time: if the callee is slow or down, so is the caller, and a chain of five
synchronous hops is only as available as the product of the five.

**Asynchronous** messaging means the sender hands a message to a **broker** (Kafka,
RabbitMQ, SQS, Pub/Sub, NATS) and moves on; the receiver processes it when it can. The
sender stays up when the receiver is down, bursts are absorbed by the queue, and one event
can feed many consumers (**publish/subscribe**). The price: the result isn't known
immediately, errors surface somewhere else, the broker is one more critical system, and you
must design for duplicates and reordering (below).

A useful rule: use a synchronous call when the caller **needs the answer to continue**
(authorize a payment before confirming an order, read a price to show it). Use an event to
**tell others that something happened** ("order placed"), when the caller doesn't need to
know who reacts or how. A **command** sent over a queue ("ship order 42") sits in between:
asynchronous, but addressed to one owner.

### Service discovery

A caller needs the current network addresses of a healthy instance. Three models:

- **Client-side discovery**: the client asks a registry (Consul, etcd, the Kubernetes API)
  for all instances and picks one itself. No extra hop; the logic lives in every client.
- **Server-side discovery**: the client calls one stable address (a load balancer); the
  load balancer knows the instances. Simple clients; one more component to run.
- **DNS**: the registry answers DNS queries. Kubernetes gives every Service a DNS name:
  `orders.shop.svc.cluster.local` resolves to the Service's virtual IP (server-side, via
  kube-proxy), or, for a headless Service, to every ready pod (client-side). The gRPC
  consequences are in [l21](../l21-grpc-services/).

Registrations must expire: instances crash without deregistering. Registries use health
checks (the registry polls) or heartbeats with a TTL (the instance renews). In Kubernetes,
readiness probes decide which pods are in a Service's endpoints ([l19](../l19-probes-shutdown/)).

### Timeouts, retries and a budget for them

[03/l07](../../03-go-devops-tooling/l07-designing-for-failure/) covered the basics: retry
only transient failures, back off exponentially with jitter, honour `Retry-After`, retry a
`POST` only with an idempotency key. In a system of services, two more problems appear.

**Retries multiply.** If each of three layers makes up to 3 attempts, one user request can
become 27 at the bottom, at the moment the bottom is struggling. Retry at one layer (usually
the one nearest the failing call), and give the whole request a deadline that every hop
inherits (l21).

**Per-call limits don't cap the total.** "At most 3 attempts per call" still triples the
traffic to a service that is completely down, which is when extra traffic hurts most. A
**retry budget** caps retries as a fraction of all traffic instead. gRPC's retry throttling
(gRFC A6) is a simple, well-tested version, and the one in this lesson's challenge:

```
tokens start at MaxTokens
every failed attempt:     tokens = max(0, tokens - 1)
every successful attempt: tokens = min(MaxTokens, tokens + TokenRatio)
a retry is allowed only while tokens > MaxTokens / 2
```

With `MaxTokens` 10 and `TokenRatio` 0.1: when everything works, the bucket stays full and
retries are allowed. When the dependency goes down, five failures drain it to the
threshold and retries stop: every call makes one attempt, so traffic stays at about 1x
instead of 3x. When the dependency recovers, each success refills a tenth of a token, so
retries come back after about 10 successes per token. First attempts are never blocked:
the budget limits *amplification*, not traffic. (Finagle and Envoy's `retry_budget` use
the same idea expressed as "retries may be at most N% of requests".)

### Circuit breakers, revisited

A breaker stops calling a dependency that keeps failing, so callers fail fast and the
dependency gets room to recover (03/l07 built one that counts consecutive failures). Two
refinements matter in services:

- **Count a failure rate over a sliding window**, with a **minimum volume**. "50% of the
  last 20 calls, once there have been at least 10" ignores a single unlucky failure at low
  traffic, and forgets old successes, so a dependency that has just died after a healthy
  hour trips the breaker in seconds rather than never. A count-based window (the last N
  outcomes) or a time-based one (the last 30 s) both work.
- **Half-open lets a few probes through**, not everyone. If all succeed, close; if one
  fails, open again for a full period. Letting every waiting caller through at once is a
  thundering herd on a service that has just come back.

Only count failures that say something about the dependency's health (timeouts, 5xx,
connection errors, `UNAVAILABLE`). A burst of bad requests (4xx) must not open the breaker
for everyone. And when the breaker is open, decide what the caller gets: an error, a cached
value, a default (a **fallback**), or a degraded feature (hide the recommendations, keep the
checkout).

### Bulkheads

A ship's bulkheads keep one flooded compartment from sinking it. In a service, a
**bulkhead** gives each dependency its own limited pool of resources, so one slow
dependency can't use them all:

```go
// at most 20 concurrent calls to the recommendations service; extra callers fail fast
var recSlots = make(chan struct{}, 20)

func callRecommendations(ctx context.Context) ([]Item, error) {
	select {
	case recSlots <- struct{}{}:
		defer func() { <-recSlots }()
	default:
		return nil, errBulkheadFull // or wait briefly with a select on ctx.Done()
	}
	return recClient.Get(ctx)
}
```

Without it, a recommendations service that hangs for 30 s ties up every goroutine,
connection and database handle in your server, and checkout fails too. Separate HTTP
client connection pools, separate worker pools per queue and separate Kubernetes
deployments for critical and non-critical traffic are all bulkheads at different sizes.

### Delivery guarantees, and why "exactly once" is an effect

A broker offers one of three guarantees:

- **At most once**: messages can be lost, never duplicated (fire and forget).
- **At least once**: messages are redelivered until acknowledged, so never lost, but a
  consumer that crashes after doing the work and before acknowledging sees it again. Every
  mainstream broker defaults to this.
- **Exactly once delivery** across a network isn't achievable in general. What systems
  offer as "exactly once" (Kafka transactions, for example) is exactly-once *processing*
  within that system. Once your consumer writes to its own database or calls an API, the
  duplicate problem is yours again.

So design for at-least-once and make the **effect** happen once: an **idempotent
consumer**. Two common ways:

- **Record what you've processed, in the same transaction as the effect.** Keep a table of
  processed event ids (or, per entity, the highest sequence number applied). In one
  transaction: check it, apply the effect, record it. A duplicate finds the record and
  does nothing. Recording it in a *separate* transaction breaks this: a crash between the
  two either loses the effect or applies it twice.
- **Make the effect naturally idempotent**: "set stock reserved for order 42 to 3 units"
  instead of "subtract 3", or an upsert keyed on the event id.

Return success to the broker only after the effect is committed. If the commit fails,
return an error so the message is redelivered; swallowing it loses the event. A message
that fails every time (a **poison message**) would block or loop forever, so brokers move it
to a **dead-letter queue** after N attempts, where it waits for a human or a repair job.

### Ordering

Brokers order messages only within a partition (Kafka) or not at all (most queues,
especially with retries and several consumers). A consumer can see "order cancelled" before
"order placed". Ways to cope:

- **Partition by entity key** (the order id) so one entity's events stay in order, and
  process each partition sequentially. Still breaks on redelivery and producer retries
  unless the broker and producer are configured for it.
- **Carry a sequence number per entity** (or a version) in each event and apply an event
  only if it's newer than what was applied. A late "placed" (seq 1) after "cancelled"
  (seq 2) is ignored: the order never reserves stock. This also handles duplicates.
- **Make the state machine tolerant**: "cancelled" for an unknown order records a
  tombstone, so the later "placed" knows not to apply.

### The dual-write problem and the transactional outbox

A service must save an order *and* publish "order placed". Whichever it does first, a crash
or error between the two leaves them inconsistent:

- Save, then publish: the publish fails (broker down, process killed). The order exists;
  nobody downstream ever hears of it. Retrying the publish helps only if the process
  survives to retry.
- Publish, then save: the save fails. Downstream reserves stock for an order that doesn't
  exist.

The database and the broker can't share a transaction (2PC across them is rarely available
and slow when it is). The **transactional outbox** fixes it with the one transaction you
do have:

1. In the same database transaction as the business change, insert the event into an
   **outbox table**. The order and its event are committed together or not at all.
2. A separate **relay** reads the outbox, publishes each event, and marks it sent (or
   deletes it) only after the broker accepted it.

The relay can crash after publishing and before marking, so it may publish an event twice:
the outbox gives at-least-once publication, and the idempotent consumer absorbs the
duplicate. Use a stable event id from the outbox row, never a new one per attempt. Relays
either poll the table (simple, a little latency) or tail the database's change log
(**change data capture**, for example Debezium reading the write-ahead log). Taking the
order no longer depends on the broker being up.

The mirror image on the consumer side is the **inbox**: store incoming messages (keyed by
id) in the consumer's database before processing, which is exactly the "processed ids"
table above.

### Sagas instead of distributed transactions

A workflow that spans services (reserve stock, charge the card, book shipping) can't be one
database transaction.

**Two-phase commit (2PC)** coordinates one: a coordinator asks every participant to
*prepare* (lock and promise), then tells all to *commit*. It gives atomicity, but every
participant holds locks while waiting for the coordinator, a coordinator failure can leave
them blocked, and most brokers and HTTP APIs can't take part. Inside one database cluster
it's fine; across services it's rarely used.

A **saga** is a sequence of local transactions, each in one service, where each step
triggers the next, and each step has a **compensating action** that semantically undoes it
(release the stock, refund the charge) if a later step fails:

- **Choreography**: each service reacts to the previous one's events. No central owner;
  easy to start, hard to follow once there are many steps (you need tracing to see the
  workflow at all).
- **Orchestration**: one orchestrator (often the service that owns the workflow, or a
  workflow engine such as Temporal) sends commands and decides the next step. The flow is
  in one place and easy to change.

Compensations aren't rollbacks: the customer may have seen the charge before the refund.
Design steps so the risky, hard-to-undo ones (charging money) come late, make every step
and every compensation idempotent (they will be retried), and give the saga's state a
"pending" that is visible to users rather than pretending it's instant.

### Evolving event schemas

Events outlive the code that wrote them: they sit in topics for days and are replayed
months later, and during a rolling update old and new producers and consumers run side by
side. The same rules as protobuf (l21) apply, plus a few for events:

- **Add fields; don't remove, rename or change the meaning of one.** Consumers ignore
  fields they don't know (**tolerant reader**).
- **Put a schema version in every event** (or use a schema registry that stores it), so a
  consumer can handle each version on purpose instead of guessing from which fields are
  missing.
- **Upgrade consumers before producers.** A consumer that understands v1 and v2 can be
  deployed while v1 is still being produced; only then switch producers to v2. Keep v1
  handling until no v1 events remain in any topic or replay source.
- A **breaking** change is a new event type or a new topic, with both published during the
  migration.

Schema registries (Confluent's for Avro, protobuf and JSON Schema; Apicurio; the cloud
providers' own) check compatibility rules at publish time, so a breaking change fails in CI
instead of in production consumers.

### Backpressure

When a producer is faster than its consumer, something has to give. **Backpressure** is
the consumer telling the producer to slow down, instead of buffering without limit until
memory runs out:

- **Bounded queues** that block or reject when full (a buffered Go channel is one; a
  `select` with `default` turns "block" into "reject").
- **Explicit rejection**: `429` / `RESOURCE_EXHAUSTED` with a retry hint, so well-behaved
  callers back off ([02/l06](../../02-go-concurrency/l06-concurrency-at-scale/) built the
  rate limiters).
- **Pull-based consumption**: consumers fetch what they can handle (Kafka consumers,
  gRPC flow control, `prefetch` limits in RabbitMQ), so the broker absorbs the backlog.
- **Load shedding**: drop the least important work first (analytics before checkout) when
  saturated.

A queue converts a load spike into latency. Watch **consumer lag** (how far behind the
consumer is) and alert on it: a lag that only grows means the consumer can't keep up, and
adding more queue doesn't fix that.

## Try it

From the challenge (run `./setup.sh` first, then `cd work`):

```bash
go run ./cmd/demo            # every component behaves
go run ./cmd/demo -chaos     # duplicates, reordering, failed and ambiguous publishes and commits
```

Before you implement anything, both stop at once with `not implemented`. Once you have
a first version, run `-chaos` with several seeds (`-seed 2`, `-seed 3`). A naive version
(publish right after saving, subtract stock without remembering what was processed) prints
`RESULT: WRONG` with reserved counts that are too high or too low; the output tells you
which way, and the broker stats show how many duplicates and redeliveries it survived.

Then work out the budget arithmetic by hand before you code it. With `MaxTokens` 10,
`TokenRatio` 0.1 and `MaxAttempts` 4, against a provider that is down: how many requests do
the first two calls make, and how many does each call after that make?

## Common mistakes

- **Publishing inside the database transaction** ("it's inside `Update`, so it's atomic").
  The broker isn't part of the transaction: the publish happens even when the commit then
  fails, and a slow broker holds the transaction (and its locks) open.
- **Recording "processed" in a separate transaction from the effect.** A crash in between
  loses or doubles the effect.
- **Acknowledging before the work is committed**, or returning success when the commit
  failed. The broker forgets the message.
- **A new event id on each publish attempt.** Consumers can't recognise the duplicate.
- **Trusting arrival order.** Retries and partitions reorder events; carry a sequence.
- **Retries at every layer with no budget.** Load multiplies exactly when the dependency
  is weakest.
- **A breaker that counts 4xx** or that lets everyone through when half-open.
- **One shared pool for everything.** One slow dependency takes all the goroutines and
  connections (no bulkhead).
- **Changing an event's meaning in place** (cents to dollars) without a new version or type.
- **Unbounded in-memory queues** as "backpressure". They move the failure to an OOM kill.

## Check yourself

1. A checkout service saves the order, then publishes "order placed", retrying the publish
   up to 5 times. Describe a sequence of events in which the event is still lost, and how
   an outbox prevents it.
2. Why can't the outbox relay guarantee each event is published exactly once, and what does
   the system rely on instead?
3. A consumer receives `cancelled` (seq 2) for order 9, then `placed` (seq 1). With a
   "highest seq applied" table, what does it do with each, and what is the final state?
4. With `MaxTokens` 10 and `TokenRatio` 0.1, how many successes does it take, after the
   bucket is empty, before retries are allowed again?
5. Which interactions in a "place order" flow would you make synchronous, and which events?
6. You add a required field to the `order.placed` event. What is the safe rollout order for
   producers and consumers, and what else must you keep handling?

<details>
<summary>Answers</summary>

1. The order is committed, then the process is killed (deploy, OOM) before or during the
   publish retries: the retries die with it, and nothing remembers that an event is owed.
   With an outbox, the event row is committed with the order; whichever relay runs next
   publishes it, however many processes died in between.
2. It can publish and then crash (or have the "mark sent" commit fail) before recording
   that it did, so it publishes again on the next run; and the broker's own acknowledgement
   can be lost. The system relies on at-least-once publication plus idempotent consumers
   that recognise the duplicate by its event id or sequence.
3. `cancelled` (seq 2 > 0): applied; nothing is reserved, so nothing to release; record
   seq 2. `placed` (seq 1 <= 2): ignored. Final state: no stock reserved for order 9, which
   is correct for a cancelled order.
4. Retries need `tokens > 5`. From 0, each success adds 0.1, so it takes about 50
   successes to climb back over the threshold: a healthy stretch of traffic, not one lucky
   call.
5. Synchronous: the payment authorization (the order can't be confirmed without the
   answer) and anything shown to the user in the response. Events: "order placed" for
   inventory, shipping, email and analytics, which don't need to answer the customer.
6. Make it optional for consumers first: deploy consumers that accept events with and
   without it (and use a version field to tell them apart), then deploy producers that
   send it. Keep handling events without it as long as any can still be delivered or
   replayed: the backlog, retention period, and any replay or backfill source.

</details>

## Further reading

- *Microservices with Go*, 2nd ed. (Alexander Shuiskov): ch. 3 (service discovery), ch. 5
  (synchronous communication, idempotency), ch. 6 (asynchronous communication: delivery
  guarantees, versioned events, partitions, offsets, dead-letter queues), ch. 11
  (reliability: retries, timeouts, fallbacks, rate limiting), ch. 15 (distributed
  scenarios: consensus, locks, and sagas instead of distributed transactions).
- *gRPC Microservices in Go* (Hüseyin Babal): ch. 2 (sagas: choreography vs orchestration,
  2PC, service discovery), ch. 6 (resilient communication: retries, circuit breakers).
- [gRFC A6: gRPC retry design](https://github.com/grpc/proposal/blob/master/A6-client-retries.md)
  (retry throttling, the token bucket used in the challenge).
- Google SRE book, [Handling Overload](https://sre.google/sre-book/handling-overload/) and
  [Addressing Cascading Failures](https://sre.google/sre-book/addressing-cascading-failures/)
  (retry budgets, load shedding).
- Chris Richardson, [microservices.io patterns](https://microservices.io/patterns/):
  transactional outbox, idempotent consumer, saga, polling publisher.
- Amazon Builders' Library, [Avoiding insurmountable queue backlogs](https://aws.amazon.com/builders-library/avoiding-insurmountable-queue-backlogs/)
  and [Making retries safe with idempotent APIs](https://aws.amazon.com/builders-library/making-retries-safe-with-idempotent-APIs/).
- Kafka documentation: [delivery semantics](https://kafka.apache.org/documentation/#semantics).
