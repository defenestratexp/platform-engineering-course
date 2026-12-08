# l25 Serverless with Go: event handlers on Cloud Run (and Lambda)

By the end you can explain what a serverless platform does between an event and your code
(cold starts, concurrency, scaling to zero, billing, timeouts), choose between Cloud Run
services, Cloud Run functions and Cloud Run jobs and name their Lambda equivalents, write a
Go handler that starts fast, reuses its clients, honours deadlines and drains on SIGTERM,
consume Pub/Sub push and Eventarc CloudEvents correctly (acknowledge, retry,
dead-letter), make an at-least-once trigger safe, and estimate what a workload will cost
before it ships.

## Why it matters on a platform team

Serverless moves the servers out of sight, not the engineering. The incidents just look
different: a function whose start-up loads a model, so every scale-out adds two seconds of
latency; a handler that acknowledges before it has done the work, so a crash loses messages
nobody notices; a poison message retried for a week; a function that scaled to 1,000
instances and took the database down; a bill that doubled because billing rounds up to
100 ms. Platform teams write the templates, the Terraform modules and the review
checklists that prevent these, and they own the shared pieces (topics, dead-letter queues,
service accounts) that every team's functions plug into.

## Concepts

### What the platform does

On a serverless container platform (Cloud Run, AWS Lambda, Azure Container Apps) you hand
over code or an image and a configuration. The platform:

1. **Receives the event** (an HTTP request, a Pub/Sub push, a scheduled tick) at its own
   front end.
2. **Picks an instance** that can take it. An instance is one running copy of your
   container (Lambda calls it an *execution environment*). If none has spare capacity, it
   **starts a new one**: that is a **cold start**.
3. **Routes the event** to it, measures how long it takes, and bills for it.
4. **Scales in**: instances idle for a while are stopped, down to zero. Nothing runs, and
   nothing is billed, while there is no traffic.

A **cold start** is everything between "need a new instance" and "the instance answers":
allocating a sandbox, fetching the image (smaller images help, and so do lazily streamed
image formats), starting the process, running your initialisation, and, on Cloud Run,
waiting for the port to accept connections (or the startup probe to pass). The platform
part is out of your hands; your part is the **initialisation**. Go is good here: a static
binary starts in milliseconds with no interpreter or JIT to warm up. What makes Go services
slow to start is almost always what `main` does before it listens: loading a large file,
fetching config or secrets from three APIs in sequence, warming a cache, running migrations.
The rule:

- Do at start-up only what **every request needs**, and do it **once**: parse config,
  create clients (which don't connect yet), read small files.
- Do what **some requests need** on first use, and cache it. Make a failed load retryable:
  `sync.Once` remembers a failure forever, so a transient error at first use breaks the
  instance until it is replaced. A mutex with a "loaded" check (or `sync.OnceValues` with
  your own retry) doesn't.
- Never do per-request work at start-up "to make requests faster". Every scale-out pays it,
  during exactly the traffic spike that caused the scale-out.

**Concurrency** is how many requests one instance handles at once. Lambda: one per
execution environment, always; 100 concurrent requests means 100 environments. Cloud Run
services: configurable per instance (default 80, up to 1,000); Go's goroutine-per-request
server is a natural fit, and 50 concurrent I/O-bound requests on one instance cost far
less than 50 instances. High concurrency means shared state in your process (clients,
caches, the dedup map) must be safe for concurrent use. Little's law sizes it:
**concurrent requests = arrival rate x duration**. 300 requests/s at 120 ms each is 36 in
flight; at a per-instance concurrency of 20, that's at least 2 instances.

**Scaling has limits you set on purpose.** Cloud Run's *max instances* and Lambda's
*reserved concurrency* cap fan-out. That cap protects whatever is behind you: a database
with 100 connections doesn't survive 500 instances each opening a pool of 10. Set the cap
from the downstream's capacity, and remember that capped requests are queued briefly and
then rejected (`429`), which event sources retry. A floor (*min instances*, Lambda
*provisioned concurrency*) keeps instances warm for latency, and is billed while idle.

**Timeouts**: every request has a maximum duration (Cloud Run: configurable up to 60
minutes for services; Lambda: up to 15 minutes; check the current limits). Work that may
run longer belongs in a job or a workflow, not a request.

**Statelessness**: an instance can be stopped at any time after it goes idle, and
consecutive requests may land on different instances. Memory and local disk are a cache,
never the record. (On Cloud Run, files written to the container's filesystem live in
memory and count against the memory limit.)

### Billing, briefly

- **Per request** (Lambda, Cloud Run *request-based* billing): you pay a fee per request plus
  compute while requests are being handled, typically priced per GB-second of memory (and,
  on Cloud Run, per vCPU-second), rounded up to a billing granularity. Lambda bills per
  1 ms today; older platforms rounded to 100 ms, which made a 120 ms request cost 200 ms.
  On Cloud Run, an instance handling 20 concurrent requests is billed once for that time,
  not 20 times: concurrency is a cost lever Lambda doesn't have.
- **Per instance** (Cloud Run *instance-based* billing, formerly "CPU always allocated"; a VM;
  a Kubernetes pod): you pay for every second the instance exists, busy or not, at a lower
  unit price, with no per-request fee.

Steady, high traffic tends to favour per-instance; spiky or low traffic, per-request. The
challenge has you compute the crossover for a given workload. Costs people forget:
egress, log volume (a JSON log line per request at 100 million requests is real money),
NAT gateways for outbound calls, minimum instances, and retries (a failed request you
retry is paid for twice).

### Cloud Run services, functions and jobs, and their Lambda equivalents

| You want | Google Cloud | AWS |
|---|---|---|
| A container that serves HTTP, scales on requests, to zero | **Cloud Run service** | Lambda (container image or zip), or App Runner; Lambda Web Adapter runs an HTTP server on Lambda |
| Just a function: source code in, platform builds and runs it | **Cloud Run functions** (formerly Cloud Functions; now built on Cloud Run) | **Lambda** with a managed runtime (Go uses the OS-only `provided.al2023` runtime with a `bootstrap` binary) |
| Run to completion, no requests, in parallel tasks | **Cloud Run jobs** (tasks with an index, retries per task) | Lambda for short work; AWS Batch or ECS tasks for long work |
| Call it on a schedule | Cloud Scheduler to the service or job | EventBridge Scheduler |
| Route events by type to a target | **Eventarc** (delivers CloudEvents over HTTP) | **EventBridge** rules |
| Queue in front of the handler | **Pub/Sub** push subscription | **SQS** event source mapping (Lambda polls the queue) |
| Fan out one event to many | Pub/Sub topic, several subscriptions | **SNS** topic, several subscribers |

A Cloud Run *function* is a Cloud Run service whose container the platform builds from
your source with the Functions Framework. Everything in this lesson applies to both.

### A Go handler that suits the platform

```go
func main() {
	// once per instance: config and clients. Nothing slow, nothing that calls out.
	cfg := mustConfig()                       // env vars: PORT, DOWNSTREAM_URL, ...
	app := newApp(cfg, &http.Client{          // ONE client: one connection pool, reused
		Transport: &http.Transport{MaxIdleConnsPerHost: 32},
	})

	srv := &http.Server{Addr: ":" + cfg.Port, Handler: app, ReadHeaderTimeout: 5 * time.Second}
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, os.Interrupt)
	defer stop()
	go func() {
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			slog.Error("serve", "err", err)
			os.Exit(1)
		}
	}()
	<-ctx.Done()                              // SIGTERM: the platform is stopping us
	sctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	if err := srv.Shutdown(sctx); err != nil { // stop accepting, finish in-flight requests
		os.Exit(1)
	}
}
```

What each part is for:

- **`PORT`**: Cloud Run tells the container which port to listen on in the `PORT`
  environment variable (8080 by default). Hard-code it and the service fails its start-up
  check the day someone changes it.
- **One `http.Client`** created at start-up. A client per request means a new TCP and TLS
  handshake per request, sockets left in `TIME_WAIT`, and on a busy instance, port
  exhaustion. Reuse also needs the response body read to the end and closed, or the
  connection can't go back to the pool.
- **Deadlines on every outbound call** (`context.WithTimeout` per call, or a client
  timeout), shorter than the request's own budget. A downstream that hangs must turn into
  a quick error, not a request held open until the platform kills it.
- **SIGTERM, then a short window.** When Cloud Run scales in or deploys a new revision it
  sends SIGTERM and, 10 seconds later, SIGKILL. `Shutdown` closes the listener at once,
  waits for in-flight requests and returns; with a timeout under 10 s you exit cleanly
  even if one request is stuck. Go's default response to SIGTERM is to die immediately,
  dropping every in-flight request: you must catch it. (Lambda is different: an
  environment is frozen between invocations, and a shutdown signal reaches your code only
  in some configurations, so flush what matters before returning from each invocation.)
- **No background work after the response.** On Cloud Run with request-based billing, and
  on Lambda, CPU is throttled or the environment frozen once no request is in progress. A
  goroutine started "to finish later" may never run. Finish the work, then answer.

To keep the code portable, put the logic behind a plain function and keep the transport in
thin adapters:

```go
// the core: no HTTP, no SDK types
func (a *App) HandleOrder(ctx context.Context, msgID string, ev OrderEvent) error

// Cloud Run: an http.Handler that decodes the push request and calls HandleOrder.
// Lambda: a function given to lambda.Start (github.com/aws/aws-lambda-go) that ranges over
// the SQS batch and calls HandleOrder for each record.
```

### Event triggers: Pub/Sub push, Eventarc and CloudEvents

A **push subscription** makes Pub/Sub call your HTTPS endpoint with each message:

```json
{
  "message": {
    "data": "eyJvcmRlcl9pZCI6Im8tMSIsImtpbmQiOiJwYXltZW50IiwiYW1vdW50X2NlbnRzIjoxMjAwfQ==",
    "messageId": "4410213097614375",
    "publishTime": "2026-12-01T10:00:00.123Z",
    "attributes": {"origin": "checkout"}
  },
  "subscription": "projects/example-project/subscriptions/orders-push"
}
```

`data` is the published bytes, **base64-encoded** (Go's `encoding/json` decodes base64 into
a `[]byte` field for you). The push carries a signed OIDC token in `Authorization` when you
configure one, and Cloud Run checks it against the `roles/run.invoker` grant before your
code runs (next lesson).

**Eventarc** routes events from many sources (Pub/Sub, Cloud Storage, audit logs, your own
publishers) to Cloud Run and delivers each as a **CloudEvent**. CloudEvents is a CNCF
specification for event metadata: required attributes `specversion` (`1.0`), `id`,
`source` and `type`, optional ones such as `time`, `subject` and `datacontenttype`. Over
HTTP it has two modes:

- **Binary mode**: the attributes travel as headers (`ce-specversion: 1.0`, `ce-id`,
  `ce-source`, `ce-type`, `ce-time`) and the body is the data itself. For a Pub/Sub event
  via Eventarc, `ce-type` is `google.cloud.pubsub.topic.v1.messagePublished` and the body is
  the same `{"message": ..., "subscription": ...}` wrapper as above.
- **Structured mode**: `Content-Type: application/cloudevents+json`, and the body is one JSON
  object holding the attributes and the data in a `data` field.

Validate the envelope before trusting the content: the spec version you support, the
attributes you rely on, and the `type` you expect. A handler wired to the wrong trigger
should refuse the event, not half-process it.

### Acknowledge, retry, dead-letter

For a push subscription, **your HTTP status is the acknowledgement**:

- **2xx** (`200`, `201`, `202`, `204`, `102`): acknowledged. Pub/Sub forgets the message. So
  answer 2xx **only after the work is committed**. Answering first and working afterwards
  loses the message whenever the work fails or the instance is stopped.
- **Anything else**, or no answer within the subscription's **ack deadline** (10 to 600 s;
  for push, how long Pub/Sub waits for your response): a negative acknowledgement. Pub/Sub
  redelivers, with backoff from the subscription's **retry policy**, and slows its push
  rate to an endpoint that keeps failing.

That second rule means **Pub/Sub retries a 400 just like a 503**. Without a dead-letter
policy, a message that can never succeed (malformed, failing validation, a bug) is retried
until it expires, possibly for days, costing money and filling logs. So:

- Configure a **dead-letter topic** with `max_delivery_attempts` (5 to 100) on the
  subscription. After that many failed deliveries the message is moved there, with its
  attributes and a delivery-attempt count, for a human or a repair job. The Pub/Sub service
  agent needs permission to publish to that topic and to acknowledge on the original
  subscription (next lesson), and the dead-letter topic needs a subscription of its own, or
  the dead-lettered messages are dropped.
- Still return **4xx for poison** and **5xx for transient** failures. Pub/Sub treats them
  the same, but your dashboards and alerts shouldn't: a burst of 5xx is an outage
  somewhere, a burst of 400s is a bad producer. (An alternative used by some teams is
  "acknowledge and park": answer 2xx for poison after writing it to your own store. It
  saves the retries and loses the platform's dead-letter tooling.)
- On AWS: an SQS queue's **redrive policy** (`maxReceiveCount`) moves a message to a
  dead-letter queue; Lambda reading SQS can report failures per message in a batch
  (`ReportBatchItemFailures`) so one poison message doesn't fail the whole batch; async
  Lambda invocations retry twice and then go to an on-failure destination; EventBridge
  rules have their own retry policy and DLQ.

### Idempotency for at-least-once triggers

Pub/Sub push, Eventarc, SQS and EventBridge are all **at least once**: duplicates happen
(a response lost after the work committed, an ack that arrived after the deadline, a
redelivery during a deploy). l22's rule applies: make the *effect* happen once, keyed by
the message ID.

Serverless adds two twists:

- **In-memory dedup is per instance and short-lived.** A duplicate can land on another
  instance, or after a scale-in. An in-memory set of recent message IDs is a cheap fast
  path, not a guarantee. The guarantee comes from a durable record with a unique key (a
  database row keyed by message ID, a Firestore document created only if absent, a
  DynamoDB conditional put) or from passing the message ID as an **idempotency key** to a
  downstream that honours it.
- **Duplicates can arrive concurrently.** With concurrency above 1, two deliveries of the
  same message can be inside the same instance at once. The second must not acknowledge
  while the first is still in progress: if the first then fails, the message has been
  acknowledged without being processed, and is gone. Make the second wait for the first's
  outcome, or answer 5xx so it comes back later.

Pub/Sub's *exactly-once delivery* option applies to pull subscriptions, not push; it
doesn't remove the need for idempotent effects anyway.

### Estimating cost before it ships

You can estimate a serverless bill from five numbers: requests per month, duration per
request, memory (and CPU) per instance, concurrency per instance, and peak rate. The
challenge walks through one case; the shape of each calculation:

```
per request billing  = requests x price_per_request
                     + requests x billed_seconds x memory_GB x price_per_GB_second
billed_seconds       = duration rounded UP to the billing granularity
instances (sized for peak) = ceil(peak_rps x duration_s / concurrency_per_instance)
per instance billing = instances x seconds_in_month x (vCPU x price_per_vCPU_s + GiB x price_per_GiB_s)
break-even requests  = per_instance_monthly / per_request_cost_of_one_request
messaging            = messages x max(size, minimum_billed_size) x (1 publish + N subscriptions)
                     x price_per_byte
```

Prices change and differ by region and tier; take them from the provider's calculator for
real decisions, and keep the model in a file next to the service so the next change of
traffic or memory can be re-run instead of re-guessed.

## Try it

From the challenge (run `./setup.sh`, then `cd work`). Build the starter and send it a
binary-mode CloudEvent by hand. Nothing is listening on port 9999, so the record can't be
written:

```bash
go build -o /tmp/pushsvc ./cmd/server
PORT=8081 DOWNSTREAM_URL=http://127.0.0.1:9999 /tmp/pushsvc
```

In another terminal:

```bash
data=$(printf '{"order_id":"o-1","kind":"payment","amount_cents":1200}' | base64 -w0)
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8081/ \
  -H 'Content-Type: application/json' \
  -H 'ce-specversion: 1.0' -H 'ce-id: 42' -H 'ce-type: google.cloud.pubsub.topic.v1.messagePublished' \
  -H 'ce-source: //pubsub.googleapis.com/projects/example-project/topics/orders' \
  -d "{\"message\":{\"data\":\"$data\",\"messageId\":\"42\"},\"subscription\":\"projects/example-project/subscriptions/orders-push\"}"
```

Predict before you run each one. The starter won't even start: it tries to fetch the fraud
model from the downstream at start-up and exits. Once you've fixed that, the request above
must come back **503**: the record failed, so Pub/Sub must redeliver. A version that
starts but still answers before doing the work returns 204 here, and the message is lost. Then change `ce-type` to
`google.cloud.storage.object.v1.finalized`: **400**. Then send SIGTERM (`kill <pid>`) while
a request is in flight and watch what the process does.

## Common mistakes

- **Heavy work in `main` before listening**: every cold start pays it, during spikes.
- **`sync.Once` around a load that can fail**: the first transient error is remembered
  forever.
- **A new `http.Client` (or SDK client) per request**, or response bodies not drained:
  handshakes on every request, connection churn, port exhaustion.
- **Acknowledging before the work is done** ("answer fast so Pub/Sub doesn't time out"):
  messages lost on every failure. Raise the ack deadline instead.
- **Work in a goroutine after the response**: CPU is throttled or frozen; it may never
  finish.
- **Not handling SIGTERM**: every deploy and scale-in drops in-flight requests.
- **No dead-letter policy**: poison messages retried until they expire.
- **A dead-letter topic with no subscription**, or without the publisher grant for the
  Pub/Sub service agent: messages are "dead-lettered" into nothing.
- **Dedup only in memory**, or acknowledging a duplicate while the original is still in
  flight.
- **Ignoring `PORT`**, or listening on `127.0.0.1` instead of all interfaces.
- **No max instances**: a burst scales you into the database's connection limit.

## AWS ↔ GCP

| Concept | Google Cloud | AWS |
|---|---|---|
| Serverless containers / functions | Cloud Run services; Cloud Run functions | Lambda; App Runner |
| Run-to-completion | Cloud Run jobs | Lambda (short), Batch / ECS tasks |
| One request per instance? | No: concurrency up to 1,000 per instance | Yes: one per execution environment |
| Cap scale-out | max instances | reserved concurrency |
| Keep warm | min instances | provisioned concurrency |
| Shutdown notice | SIGTERM, then SIGKILL 10 s later | environment frozen; shutdown event only in some configurations |
| Push events to a handler | Pub/Sub push subscription; Eventarc (CloudEvents) | SNS to Lambda; EventBridge rules; SQS event source mapping (Lambda polls) |
| Event envelope | CloudEvents (Eventarc); Pub/Sub push wrapper | event-source-specific JSON (SQS, SNS, EventBridge shapes) |
| Retry limit, then park | dead-letter topic, `max_delivery_attempts` | SQS redrive policy (`maxReceiveCount`), on-failure destinations, EventBridge DLQ |
| Ack window | subscription ack deadline (10-600 s) | SQS visibility timeout |

## Check yourself

1. A Go service fetches a 300 MB model from Cloud Storage in `main`. p50 latency is 40 ms
   but p99 is 4 s, and it gets worse during traffic spikes. Why, and what do you change?
2. Pub/Sub pushes a message; the handler answers `400`. What does Pub/Sub do, and what
   stops it doing that forever?
3. Two deliveries of the same message ID arrive at one instance 10 ms apart. The first is
   still writing its record. What must the second do, and why not just answer 200?
4. Why is the SIGTERM shutdown timeout in the example 8 seconds, and what happens without
   any SIGTERM handling?
5. 200 requests/s at 250 ms each, per-instance concurrency 25. How many instances does
   that need at minimum? How many Lambda execution environments?
6. Billing rounds up to 100 ms and your handler takes 101 ms. What does shaving 2 ms off
   do to the bill?

<details>
<summary>Answers</summary>

1. Every new instance downloads the model before it can answer, so every scale-out adds
   seconds of latency for the requests routed to the new instance, and spikes cause the
   most scale-outs. Load it lazily on first use (if only some requests need it), keep it in
   memory for the instance's life, make a failed load retryable; or shrink it, or move the
   model to a separate service with min instances.
2. It treats it as a negative acknowledgement and redelivers it with backoff, exactly as
   for a 5xx. A dead-letter policy on the subscription stops it: after
   `max_delivery_attempts` deliveries the message is moved to the dead-letter topic.
3. Wait for the first delivery's outcome and answer with it (or answer 5xx so the message
   comes back). Answering 200 immediately acknowledges the message; if the first delivery
   then fails, both copies are acknowledged and the message is lost.
4. Cloud Run sends SIGKILL 10 seconds after SIGTERM; 8 s leaves time to exit cleanly (flush
   logs, close clients) even if a request is stuck. Without handling, Go exits on SIGTERM
   at once and every in-flight request fails.
5. 200 x 0.25 = 50 requests in flight; 50 / 25 = 2 instances. Lambda needs about 50
   environments, one per concurrent request.
6. It halves the compute part of the bill: 101 ms is billed as 200 ms, 99 ms as 100 ms.
   Rounding makes a small optimisation just over a boundary worth a lot, and the same
   optimisation anywhere else worth nothing.

</details>

## Further reading

- *Hands-On Serverless Applications with Go* (Mohamed Labouardy). The book is about AWS
  Lambda; this lesson maps it to Cloud Run. ch 1 (FaaS and its trade-offs, cold starts,
  statelessness), ch 3 (the handler model, execution roles), ch 6 (deploying, versions and
  aliases), ch 8 (concurrency, throttling, reserved concurrency as a cap), ch 10 (testing
  handlers), ch 11 (monitoring and tracing), ch 12 (securing functions, least privilege),
  ch 13 (cost: what is billed, rounding, memory sizing, reusing warm state). Some
  platform details in the book have changed since it was written (the `go1.x` runtime is
  retired, billing is per millisecond); the official docs below are current.
- *Event-Driven Architecture in Golang* (Michael Stack): ch 6 (delivery guarantees,
  deduplication with message IDs, dead-letter queues), ch 11 (deploying event-driven
  services to the cloud).
- Cloud Run: [container runtime contract](https://cloud.google.com/run/docs/container-contract)
  (PORT, SIGTERM), [concurrency](https://cloud.google.com/run/docs/about-concurrency),
  [billing settings](https://cloud.google.com/run/docs/configuring/billing-settings),
  [tips for general development](https://cloud.google.com/run/docs/tips/general).
- Pub/Sub: [push subscriptions](https://cloud.google.com/pubsub/docs/push),
  [dead-letter topics](https://cloud.google.com/pubsub/docs/handling-failures),
  [retry policy](https://cloud.google.com/pubsub/docs/handling-failures#subscription_retry_policy).
- [Eventarc and CloudEvents](https://cloud.google.com/eventarc/docs/cloudevents);
  [CloudEvents HTTP binding](https://github.com/cloudevents/spec/blob/main/cloudevents/bindings/http-protocol-binding.md).
- AWS: [Lambda execution environment](https://docs.aws.amazon.com/lambda/latest/dg/lambda-runtime-environment.html),
  [Lambda with SQS](https://docs.aws.amazon.com/lambda/latest/dg/with-sqs.html),
  [building Lambda functions with Go](https://docs.aws.amazon.com/lambda/latest/dg/lambda-golang.html).
