# l23 Testing APIs between services: contracts, fuzzing and load

By the end you can explain what each kind of test proves about an API that other teams
depend on, write and verify consumer-driven contracts, keep API responses under golden-file
control, fuzz an HTTP handler, decide when a real dependency in a container beats a fake,
and run a load test whose percentiles you can trust.

## Why it matters on a platform team

[l14](../l14-testing/) tested one service from the inside: units, handlers, the whole
stack with fakes, and the real database. Once other teams call your API, the hard question
changes from "does my service work?" to "will this change break someone else's?" Platform
teams usually own the machinery that answers it: contract verification in CI, the shared
test environments (or the decision to stop relying on them), and the load-test tooling
that tells a team whether its new version can take production traffic. This lesson adds
those layers. It assumes [01/l12](../../01-go-core/l12-testing/) (table tests, fuzzing,
golden files) and l14.

## Concepts

### What each layer proves

| Test | Proves | Doesn't prove |
|---|---|---|
| unit / handler (l14) | my code does what I meant | that what I meant is what callers expect |
| spec conformance (15/p2) | my responses match my own OpenAPI document | that callers use the spec the way I think |
| consumer-driven contract | every known consumer's actual usage still works | anything about consumers that didn't publish a contract |
| end-to-end in a shared environment | the deployed versions work together, today | much, when it's flaky; it fails for reasons nobody owns |
| load test | the service meets its latency target at a given rate | correctness |

End-to-end tests across many services are slow, flaky and owned by nobody, so a failure
is usually ignored. Contract tests move most of what they were checking into each
provider's own CI, where a failure points at one change and one owner.

### Consumer-driven contracts

In a **consumer-driven contract** the consumer writes down what it actually relies on, and
the provider proves it still delivers that. The usual flow (Pact is the best-known tool;
Spring Cloud Contract is another):

1. **The consumer's tests** run against a mock of the provider. Each interaction the test
   sets up ("given an item exists, GET `/v1/items/42` returns 200 with an `id` and a
   numeric `quantity`") is recorded into a **contract file** (a "pact").
2. The contract is published to a **broker**, tagged with the consumer's version and
   branch.
3. **The provider's CI** fetches every consumer's contract and **verifies** it: replays
   each request against the real provider (with its database and dependencies stubbed or
   seeded) and checks each response against the expectation.
4. Before deploying either side, a **can-i-deploy** check asks the broker whether the
   versions about to meet in that environment have verified against each other.

Three ideas make it work:

- **Only what the consumer reads.** A contract lists the fields the consumer uses, not the
  whole response. The provider may add fields, or change fields nobody reads, freely; it
  learns exactly which changes break whom. This is the tolerant-reader rule (l20) made
  checkable.
- **Matchers, not example values.** A consumer rarely cares that `quantity` is `120`, only
  that it's a number. Matchers ("same type", "matches this regex", "an array of at least
  one of these") keep contracts from failing on test data.
- **Provider states.** "Given an item exists" names a precondition. The provider supplies a
  function per state that puts its data into that state before the interaction runs. The
  contract stays declarative; the provider decides how to seed its own database.

What contracts don't do: they don't check behaviour the consumer didn't express (rate
limits, side effects, timing), they say nothing about consumers who didn't publish one,
and a consumer that over-specifies (exact values everywhere) makes the provider's life
miserable. They complement a spec; they don't replace it.

**Spec-based alternatives.** If the provider publishes an OpenAPI document and consumers
generate clients from it, "contract testing" can mean checking the implementation against
the spec (schemathesis, Dredd, or 15/p2's acceptance tests) plus a breaking-change check
on the spec itself (15/p1). That catches spec drift, but not "consumer X depends on a field
the spec marks optional". Many organisations use both.

### Golden files for API responses

A **golden file** stores the expected output of a test (a JSON response, an error body, a
rendered template) in `testdata/`; the test compares against it and an `-update` flag
rewrites it ([01/l12](../../01-go-core/l12-testing/) shows the mechanics). For APIs they
are a cheap, reviewable record of the exact wire format: a change to a response shows up as
a diff in code review, where someone can ask "is this breaking?".

Make responses deterministic before you golden them: inject the clock and the id generator,
sort map-derived lists, and either normalise or mask volatile fields (`"created_at":
"<time>"`) before comparing. Compare parsed JSON, or JSON re-encoded with indentation, so a
change in whitespace or member order doesn't fail the test unless member order is part of
your contract.

### Real dependencies in containers

A fake (l14) is fast and lets you script failures, but it encodes your assumptions about
the dependency. A **real dependency in a throwaway container** (Postgres, Redis, Kafka, a
cloud emulator) catches what a fake can't: the SQL that a real planner rejects, the
isolation level that lets two transactions both pass, the Kafka setting that reorders your
messages. **Testcontainers** (a library for Go and other languages) starts a container
from test code, waits for it to be ready, hands the test its address, and removes it
afterwards; l14 did the same with a container managed by `setup.sh`.

Rules of thumb: start one container per package (in `TestMain`), not per test; give each
test its own database or schema so tests can run in parallel; gate these tests behind
`-short` or a build tag so the default `go test` stays fast; and remember CI runners in
Kubernetes often have no Docker socket, which needs a plan (a remote Docker host,
Docker-in-Docker, or a service container provided by the CI system).

### Fuzzing handlers

Go's native fuzzing (01/l12) generates inputs from a seed corpus and mutates them, looking
for crashes and broken invariants. Handlers are good targets, because their input is
attacker-controlled by definition:

```go
func FuzzCreateItem(f *testing.F) {
	f.Add(`{"sku":"AB-1","name":"x","quantity":1}`)
	f.Add(`{"sku":"","quantity":-1}`)
	f.Add(`[]`)
	h := inventory.New(inventory.Config{})
	f.Fuzz(func(t *testing.T, body string) {
		req := httptest.NewRequest("POST", "/v1/items", strings.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req) // a panic fails the fuzz test
		if rec.Code >= 500 {
			t.Fatalf("input %q gave %d: bad input must be a 4xx", body, rec.Code)
		}
		if rec.Code >= 400 && !strings.HasPrefix(rec.Header().Get("Content-Type"), "application/problem+json") {
			t.Fatalf("input %q: error without problem+json", body)
		}
	})
}
```

```bash
go test -fuzz=FuzzCreateItem -fuzztime=30s
```

The invariants are the point: "never 5xx for client input", "every error is
problem+json", "decode(encode(x)) == x" for your own codecs, "the cursor I return always
parses". Fuzzing finds panics on nil maps, integer overflows in pagination, and inputs
your validation forgot. A failing input is saved under `testdata/fuzz/` and becomes a
regular test case from then on.

### Load testing basics

A load test answers "at this request rate, what latency and error rate do users get?",
which is what an SLO is written in ([12/l02](../../12-observability/l02-alerting-and-slos/)).
Getting a trustworthy answer takes more care than pointing a tool at a URL.

**Open and closed models.** A **closed-model** load generator has N virtual users, each
sending its next request when the previous one returns. When the server slows down, the
generator slows down with it, so it sends fewer requests exactly when the server struggles.
Real traffic is mostly **open**: users arrive at a rate that doesn't depend on how your
server is doing. An open-model generator sends requests on a schedule (say 100 per second)
whatever happens.

**Coordinated omission.** A closed-model tool that measures each request from when it was
*sent* leaves out the requests that *should* have been sent while it was waiting. If the
server freezes for a second, the tool records one slow request instead of the hundred users
who would have waited. Latency percentiles from such a tool can be wildly optimistic. The
fix is to measure from when each request was **due** (its scheduled time), which an
open-model tool does naturally, and which some closed-model tools correct for.

The Try it section below measures the same freezing server both ways.

**Percentiles, not averages.** Report p50, p90, p99 and the maximum. An average hides the
tail, and the tail is what users notice and what fans out: a page that makes 20 backend
calls sees each call's p95 on most page loads. Don't average percentiles across instances
or time windows; merge histograms instead.

**A test you can believe:**

- Run against an environment shaped like production (same instance sizes, same limits,
  realistic data volume), never against a laptop, and never against production without a
  plan.
- Warm up first (connection pools, caches and autoscalers all start cold), then hold a
  steady rate long enough to see garbage collection, compactions and cron jobs.
- Ramp the rate in steps to find the knee: the rate where latency starts climbing fast.
  Capacity is a little below the knee, not at the point of collapse.
- Make sure the generator isn't the bottleneck (watch its own CPU), and put it close to
  the target so you measure the service, not the internet.
- Record errors with latencies: a fast 503 is not a good response.

Tools: **k6** (scripted scenarios, open-model "arrival rate" executors), **vegeta**
(constant-rate HTTP attacks, latency histograms), **wrk2** (a constant-rate wrk), and
**ghz** for gRPC. Their default modes differ; check whether yours is open or closed.

## Try it

The coordinated-omission effect, measured. Save as `main.go` in an empty module and
`go run .` (it takes about 12 seconds):

```go
// A server that answers in 1ms but freezes for 1s every 2s, measured two ways.
package main

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"slices"
	"sync"
	"time"
)

func main() {
	start := time.Now()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if el := time.Since(start) % (2 * time.Second); el >= time.Second {
			time.Sleep(2*time.Second - el) // frozen until the next 2s boundary
		}
		time.Sleep(time.Millisecond)
	}))
	defer srv.Close()
	const run, every = 6 * time.Second, 10 * time.Millisecond // 100 requests/s wanted

	// closed model: one client sends the next request when the last one returns
	var closed []time.Duration
	for t0 := time.Now(); time.Since(t0) < run; {
		s := time.Now()
		http.Get(srv.URL)
		closed = append(closed, time.Since(s))
	}

	// open model: a request is due every 10ms whatever happens; latency counts from when it was due
	var mu sync.Mutex
	var open []time.Duration
	var wg sync.WaitGroup
	t0 := time.Now()
	for i := 0; time.Duration(i)*every < run; i++ {
		due := t0.Add(time.Duration(i) * every)
		time.Sleep(time.Until(due))
		wg.Add(1)
		go func() {
			defer wg.Done()
			http.Get(srv.URL)
			mu.Lock()
			open = append(open, time.Since(due))
			mu.Unlock()
		}()
	}
	wg.Wait()
	report("closed", closed)
	report("open  ", open)
}

func report(name string, d []time.Duration) {
	slices.Sort(d)
	p := func(q float64) time.Duration { return d[int(q*float64(len(d)-1))].Round(time.Millisecond) }
	fmt.Printf("%s: %4d requests  p50 %-6v p90 %-6v p99 %-6v max %v\n", name, len(d), p(0.5), p(0.9), p(0.99), p(1))
}
```

A typical run:

```
closed: 2538 requests  p50 1ms    p90 1ms    p99 1ms    max 1.002s
open  :  600 requests  p50 3ms    p90 802ms  p99 982ms  max 1.002s
```

The server was frozen half the time. The closed-model numbers say p99 is 1 ms: the client
sat in the frozen request while the requests it would have sent were never counted. The
open-model numbers say what users arriving at 100/s would have seen: 1 in 10 waited 800 ms
or more.

Then the challenge: build a contract verifier and run the `checkout-web` contract against
your l20 inventory API.

## Common mistakes

- **Contracts with exact values everywhere.** Every change to test data breaks a consumer's
  contract. Use type and regex matchers for anything the consumer doesn't truly depend on.
- **Contracts that list the whole response.** The provider can no longer change anything.
  List what the consumer reads.
- **Provider states that depend on test order** ("the item created two interactions ago").
  Each state sets up what its interaction needs, on its own.
- **Verifying contracts only on the main branch.** The check belongs before merge, and
  before each deploy (can-i-deploy).
- **Golden files full of timestamps and random ids.** They fail every run until someone
  learns to run `-update` without reading the diff, which makes them useless.
- **Fuzzing without invariants.** "It didn't panic" is a start; "it never returned 5xx for
  client input" is a test.
- **Load testing with a closed-model tool and believing its p99.**
- **Averaging latencies,** or averaging percentiles across pods.
- **A load generator that is itself saturated,** or that runs across the internet from a
  laptop.

## Check yourself

1. A provider renames a response field that no consumer's contract mentions. What does
   contract verification report, and why is that the right answer?
2. Why does a consumer's contract use a type matcher for `quantity` instead of the value
   `120` it saw in its test?
3. What is a provider state, and who implements it?
4. A load tool with 10 virtual users reports p99 = 40 ms. During the run, the service
   paused for 2 s twice. Why might the real p99 for users be far worse?
5. Name two invariants worth fuzzing a JSON API handler against.
6. When would you choose a real database in a container over a fake, and what does it cost?

<details>
<summary>Answers</summary>

1. Nothing: no consumer relies on it, so no consumer breaks. Consumer-driven contracts
   tell the provider exactly which changes are safe, which is what lets it change at all.
2. The consumer only relies on it being a number; the value comes from test data the
   provider seeds however it likes. An exact value would fail verification whenever the
   provider's state sets up different data, without anything being broken.
3. A named precondition in the contract ("an item with SKU X exists"). The provider team
   implements a function per state that puts the provider's data into that state before
   the interaction is replayed.
4. It's a closed-model tool: during each pause, its 10 users each waited in one request,
   so only about 10 slow samples were recorded, while open traffic would have kept
   arriving and queueing for the whole 2 s. Measuring from send time also drops the
   waiting that requests would have done before being sent (coordinated omission).
5. Never a 5xx (or a panic) for client input; every error is problem+json with a matching
   status; a create followed by a get returns what was sent; a returned cursor always
   parses.
6. When behaviour depends on the dependency's real semantics (SQL dialect, constraints,
   transactions and isolation, broker ordering), which a fake would just assume. It costs
   speed (seconds to start), a Docker-capable environment in CI, and care to isolate tests
   from each other.

</details>

## Further reading

- *Modern REST API Development in Go* (Jesús Espino): ch. 10 (testing: unit, integration,
  end-to-end, mocks, testcontainers, `httptest`), ch. 11 (testing from an OpenAPI spec).
- *gRPC Microservices in Go* (Hüseyin Babal): ch. 7 (testing microservices: the test
  pyramid, mocks, integration tests with containers, end-to-end with Compose).
- *Microservices with Go*, 2nd ed. (Alexander Shuiskov): ch. 9 (unit and integration
  testing), ch. 14 (performance: benchmarks and profiling).
- [Pact documentation](https://docs.pact.io/): consumer tests, provider verification,
  provider states, matching, can-i-deploy.
- Martin Fowler, [Consumer-Driven Contracts](https://martinfowler.com/articles/consumerDrivenContracts.html)
  and [The Practical Test Pyramid](https://martinfowler.com/articles/practical-test-pyramid.html).
- [Go fuzzing](https://go.dev/doc/security/fuzz/) and
  [testing.F](https://pkg.go.dev/testing#F).
- [Testcontainers for Go](https://golang.testcontainers.org/).
- Gil Tene, "How NOT to Measure Latency" (talk), on coordinated omission; the
  [wrk2 README](https://github.com/giltene/wrk2) explains it briefly.
- [k6 executors](https://grafana.com/docs/k6/latest/using-k6/scenarios/executors/) (open
  and closed models) and [vegeta](https://github.com/tsenart/vegeta).
