# l06 challenge: a collector that heals itself

**Type:** build to a contract (the starter works only when nothing goes wrong). **Time:**
2-3 hours.

The metrics collector polls a metrics endpoint that runs as three replicas, forever. Last
quarter's incident reviews, in order:

- **The silent collector.** The poll loop hung on a half-open connection at 02:10. The
  process stayed up, `/healthz` stayed green, and the dashboards were flat until 09:30. The
  supervisor we have restarts the loop when it *returns* an error; a loop that never returns
  is never restarted.
- **The crash.** One malformed sample made the poll loop panic, which took down the whole
  process, and with it every other loop in it.
- **The slow replica.** Collection p99 is 800ms because one replica in ten is having a bad
  moment, while the other two answer in 20ms. The hedging code asks every replica every
  time, never cancels the slower ones (they pile up), and when all three fail the error only
  mentions one of them.
- **The 429s.** The metrics API allows 5 requests per second and 40 per minute per client.
  Our limiter resets its counters on fixed windows, so we sent 10 requests in 50ms across a
  window boundary, and it doesn't really do per-minute at all. A poll that gave up waiting
  also kept its place in line.

Fix the package so all four stay fixed.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go test -race ./...
go doc -all .
go run ./cmd/collector -duration 5s -hang-every 8   # the demo: watch it never recover
```

`work/` is a module, `example.com/collector`, standard library only:

| File | What's in it |
|---|---|
| `errors.go` | the sentinel errors and error types; leave them as they are |
| `supervise.go` | `Ward`, `Policy`, and a `Supervise` that only restarts wards that return an error |
| `hedge.go` | a `Hedge` that asks everyone at once and never tells the losers to stop |
| `limit.go` | `Tier` and a `Limiter` built on fixed windows |
| `collector_test.go` | three small tests the starter passes |
| `cmd/collector/` | a demo that wires the three together; read it, you don't need to change it |

## Contract

The doc comments on `Supervise`, `Hedge` and `Limiter` are the contract. In short:

**`Supervise(ctx, policy, ward)`**

- Each ward instance gets its own context (derived from `ctx`) and its own `pulse`.
- **Hung** (no pulse from the current instance for `Timeout`): cancel that instance's
  context with a cause wrapping `ErrNoHeartbeat`, and start the next instance **within 50ms
  of the timeout**, without waiting for the hung one to return. Pulses from a replaced
  instance count for nothing.
- **Failed** (returns an error, or **panics**): restart at once. A panic must not crash the
  process; its reason is a `*PanicError`.
- `MaxRestarts` restarts at most, then return a `*GaveUpError` (wrapping `ErrGaveUp` and
  the last reason). `OnRestart(n, reason)` before each restart.
- Ward returns nil: return nil. `ctx` ends: return `context.Cause(ctx)` within 100ms.
- When `Supervise` returns, every instance it started has returned.

**`Hedge(ctx, n, delay, fetch)`**

- Replica 0 at once; then the next replica after `delay` with no success, or **at once
  when a replica fails**. `delay <= 0` asks all `n` at once.
- **First success wins**: no new replicas, every other fetch cancelled with
  `ErrLostRace` as its cause, return within 50ms of the winning answer.
- **All fail**: an error joining one `*ReplicaError` per replica, so `errors.Is` finds every
  fetch's error.
- `ctx` ends: return `context.Cause(ctx)` within 50ms; already done: no fetch at all.
- When `Hedge` returns, every fetch it started has returned.

**`Limiter` (`NewLimiter(tiers...)`, `Wait(ctx)`, `Allow()`)**

- For every tier, never more than `Limit` grants in **any** window of length `Per` (a
  sliding window), across all goroutines.
- A grant counts against every tier at once; a caller that is waiting or gave up holds
  nothing from any tier.
- A waiter is granted within 30ms of the moment every tier allows it.
- `Wait` with a cancelled context returns `context.Cause(ctx)`.
- No goroutines started; no `Close`.

Exported names and signatures stay as they are.

## Done when

- Your own tests (in a new file, not `collector_test.go`) cover a ward that hangs, a ward
  that panics, a hedge where the first replica is slow, and a limiter with two tiers.
- The demo recovers: `go run ./cmd/collector -duration 5s -hang-every 8` prints a restart
  after every hang and keeps polling, and never more than 5 polls in any second.
- `gofmt -l .` lists nothing and `go vet ./...` is clean.
- `../verify.sh` exits 0. It needs the race detector (cgo and a C compiler); without them it
  exits 2.

`verify.sh` adds hidden tests that use only the exported API, and runs everything with
`-race` **three times** (`-count=3`, about 20 seconds per run). They:

- run wards that pulse, hang, hang and then keep pulsing after being replaced, return
  errors, and panic, and measure when each replacement started against the last pulse;
- race fake replicas with known latencies and failures, check which one won, when each one
  started, and what `context.Cause` each loser saw; then run 200 random hedges at once;
- record the moment of every grant from many goroutines against one- and two-tier limiters
  and check every sliding window, including a burst across a window boundary and a waiter
  that gives up;
- compare `runtime.NumGoroutine()` before and after every test.

Timing checks allow 60ms of scheduling slack, and window checks 30ms, so a correct solution
passes on a busy laptop under `-race`. A solution that passes once but fails one of the
three runs has a real bug.

## Rules

- No AI assistance. `go doc context`, `go doc time`, `go doc errors`, `go doc sync`, the
  tutorial and l01-l04 are your references.
- Before writing code, sketch in `MY-NOTES.md` the goroutines `Supervise` and `Hedge` will
  run, which channel each one owns, and every place one could block forever.
- Don't edit `verify.sh`, `starter/`, `errors.go`, or `collector_test.go`.
