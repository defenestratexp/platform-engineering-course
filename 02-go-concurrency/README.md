# 02 Go concurrency ★

Goroutines, channels and `select`; the memory model, `sync` and `sync/atomic`; `context` and
cancellation; the patterns platform code is built from (pipelines, fan-out/fan-in, bounded
worker pools, `errgroup`, rate limiting); finding races, leaks and deadlocks in a running
service; and keeping long-running concurrent code healthy at scale (heartbeats and
supervision, hedged requests, multi-tier rate limits, error design, the runtime scheduler).

Almost every Go program a platform team owns is concurrent: a controller watching thousands
of objects, a CLI that checks 400 services at once, an HTTP server handling requests in
parallel. Concurrency bugs are also the ones that pass every test on a laptop and page
someone at 3am: a goroutine leak that takes a week to exhaust memory, a deadlock that needs
two particular requests at the same moment, a data race that corrupts one value in a
million. The lessons explain the **mechanisms** (what blocking means, what "happens before"
guarantees, what cancelling a context actually does), and the challenges are graded with
the race detector, stress tests and goroutine-leak checks.

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [Goroutines and channels: the scheduler, blocking, closing, nil channels, `select`, happens-before](l01-goroutines-channels/) | break/fix: a log-shipping pipeline with a deadlock, a double close and a goroutine leak | Go 1.25+, gcc |
| l02 | [`sync` and the memory model: races, mutexes, `Once`, `WaitGroup`, atomics, copying locks](l02-sync-and-memory-model/) | build: a TTL cache that loads each missing key once, however many callers ask | Go 1.25+, gcc |
| l03 | [Context and cancellation: the rules, causes, deadlines, `AfterFunc`, HTTP and `exec`](l03-context-cancellation/) | build: a multi-stage job runner that stops within 100ms and leaks nothing | Go 1.25+, gcc |
| l04 | [Concurrency patterns: pipelines, worker pools, `errgroup`, semaphores, rate limits, backpressure](l04-concurrency-patterns/) | build: a fleet health scanner with a concurrency cap, timeouts and two failure modes | Go 1.25+, gcc (`errgroup` vendored) |
| l05 | [Debugging concurrency: the race detector, goroutine dumps, pprof, traces, production failures](l05-debugging-concurrency/) | break/fix: a service with a slow goroutine leak, a lock-ordering deadlock and a race | Go 1.25+, gcc, curl |
| l06 | [Concurrency at scale: confinement, or-done/tee/bridge, error design, heartbeats, hedging, multi-tier limits, supervision, the scheduler](l06-concurrency-at-scale/) | build: a self-healing collector with a heartbeat supervisor, hedged requests and a two-tier rate limiter | Go 1.25+, gcc |

Order: do them in order. l02 uses l01's channels for its in-flight loads; l03 builds on
both; l04 combines everything; l05 is about finding the bugs the first four teach you to
avoid; l06 builds on l03 and l04 for code that has to keep running for weeks.

## Prerequisites

- [01 Go core](../01-go-core/), especially l04 (closures and `defer`), l06 (interfaces and
  method sets: why a struct with a mutex needs a pointer receiver), l08 (errors: `%w`,
  `errors.Is`/`As`) and l12 (testing, `httptest`, the race detector).
- [03 Go for DevOps tooling l05](../03-go-devops-tooling/l05-automating-commands/) used
  `errgroup.SetLimit` and `exec.CommandContext` briefly. This module explains what is
  underneath them. You can do it before or after module 03.
- Go 1.25 or newer. The challenges are tested on Linux with Go 1.27.
- **The race detector is required.** It needs cgo (`go env CGO_ENABLED` prints `1`) and a C
  compiler such as `gcc`. Without them every `verify.sh` here exits 2 (not runnable).

## How the challenges work

```bash
cd l01-goroutines-channels/challenge
cat README.md     # the ticket or the contract
./setup.sh        # copies starter/ to work/ (git-ignored)
cd work
go vet ./... && go test -race ./...
#  ... fix or build, write your own tests, keep MY-NOTES.md ...
cd .. && ./verify.sh   # 0 = PASS, 1 = FAIL, 2 = not runnable (environment, not you)
```

Every `verify.sh` in this module:

1. copies `work/` to a temporary directory, so your files are never changed;
2. puts back the starter's own test file, so editing it doesn't help;
3. requires `gofmt -l` to list nothing and `go vet ./...` to be clean;
4. adds **hidden tests** that use only the package's exported API, and runs them with
   `go test -race`. They stress the code from many goroutines, time how quickly it stops,
   and count goroutines before and after to catch leaks (`runtime.NumGoroutine`, the
   standard library's version of what `go.uber.org/goleak` does).

The hidden tests check behaviour, never how you wrote it. Concurrency bugs are timing
dependent, so a broken solution can occasionally pass once: run `verify.sh` a few times
before you believe a PASS, the same way you would rerun a flaky CI job before trusting it.

## Further reading

- *Learning Go* (Jon Bodner), 2nd ed.: ch. 12 (concurrency) and ch. 14 (the context) are
  cited in each lesson's Further reading section.
- *Concurrency in Go* (Katherine Cox-Buday): ch. 1 (race conditions, deadlock, livelock,
  starvation) with l02 and l05; ch. 2 (CSP, channels or locks) and ch. 3 (Go's building
  blocks) with l01 and l02; ch. 4 (patterns, pipelines, the context package) with l03, l04
  and l06; ch. 5 (concurrency at scale) with l03, l04 and l06; ch. 6 (the runtime scheduler)
  with l05 and l06; Appendix A (goroutine errors, the race detector, pprof) with l05.
- [The Go Memory Model](https://go.dev/ref/mem),
  [Data Race Detector](https://go.dev/doc/articles/race_detector),
  [Diagnostics](https://go.dev/doc/diagnostics),
  [Effective Go: Concurrency](https://go.dev/doc/effective_go#concurrency).
