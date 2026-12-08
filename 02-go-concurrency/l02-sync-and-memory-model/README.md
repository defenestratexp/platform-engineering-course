# l02 `sync` and the memory model: sharing memory without corrupting it

By the end you can tell a data race from a race condition, say what the Go memory model
promises (and what it doesn't), protect shared state with `sync.Mutex` and `sync.RWMutex`,
do one-time initialisation with `sync.Once` and `sync.OnceValue`, wait for goroutines with
`sync.WaitGroup` (including `WaitGroup.Go`), choose between a map with a lock, `sync.Map`
and atomics, and spot a copied lock before it bites.

## Why it matters on a platform team

Channels move data between goroutines; a lot of real state just **sits** somewhere and is
read and written by many goroutines: an in-memory cache of cluster metadata, a rate-limit
table, the counters behind `/metrics`, a client created lazily on first use. Get the locking
wrong and you get the worst kind of bug: a value that's wrong one time in a million, a
`fatal error: concurrent map writes` that kills the pod under load, or a thundering herd of
identical requests to a backend the cache was supposed to protect.

## Concepts

### Data races and race conditions

A **data race**: two goroutines access the same memory location at the same time, at least
one access is a write, and nothing orders them. In Go a data race is a bug, full stop. The
result is not "one of the two values": a racing read can see a torn value (half of an
interface or a slice header), and a racing map write can crash the program. The compiler and
CPU are allowed to reorder and cache memory operations that aren't synchronised, so code
that "looks" ordered isn't.

A **race condition** is broader: the outcome depends on timing, even with no data race.

```go
// No data race (every access is locked), but still a race condition:
if c.Get(key) == nil { // goroutine A and B both see nil...
	c.Set(key, load()) // ...and both load. Check-then-act needs ONE critical section.
}
```

The race detector (`go test -race`, l05) finds data races. It can't find race conditions;
for those you need to think about which operations must be **atomic as a group**, and stress
tests that make the bad interleaving likely.

### The memory model in one page

The **Go memory model** defines when a write in one goroutine is guaranteed to be visible to
a read in another. The core idea is **happens before** (the current text of the memory
model says "synchronized before" for the cross-goroutine part): if write W happens before
read R, R sees W (or something later). Within one goroutine, statements happen in program order. Between
goroutines, only synchronisation creates order:

| Synchronisation | Guarantee |
|---|---|
| `go f()` | the `go` statement happens before `f` starts |
| channel send / close | happens before the matching receive completes (l01) |
| `mu.Unlock()` | the n-th unlock happens before the (n+1)-th `Lock` returns |
| `once.Do(f)` | `f` returning happens before any `once.Do` returns |
| `wg.Done()` (or a `wg.Go` function returning) | happens before the `wg.Wait` it unblocks returns |
| `sync/atomic` operations | behave as if sequentially consistent: if B observes A's effect, A happens before B |

Without one of these there is **no** guarantee, however long you `time.Sleep`. A sleep makes
a race unlikely; it doesn't make it correct.

The model also promises that a racy program can't do *anything at all* (unlike C): a racing
read of a single word returns some value actually written. That limits the damage. It
doesn't make racy code correct, and multiword values (strings, slices, interfaces) can still
tear.

### `sync.Mutex` and `sync.RWMutex`

A mutex makes a block of code a **critical section**: one goroutine at a time.

```go
type Counter struct {
	mu sync.Mutex
	n  map[string]int // guarded by mu
}

func (c *Counter) Inc(k string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.n[k]++
}
```

Conventions that keep it maintainable:

- Put the mutex **next to the fields it guards** and say so in a comment.
- Keep critical sections **short**. Never hold a lock across a network call, a disk write
  or a callback into code you don't control: everyone else waits for the slowest backend,
  and a callback that takes the same lock deadlocks. Go mutexes are **not reentrant**:
  locking a mutex you already hold blocks forever.
- `defer mu.Unlock()` right after `Lock` unless the critical section must end before the
  function does.
- Use **pointer receivers** for every method of a type with a mutex in it.
- A zero `Mutex` is unlocked and ready; no constructor needed.

`sync.RWMutex` allows many readers (`RLock`/`RUnlock`) or one writer (`Lock`). It helps
only when reads are frequent, critical sections are not tiny, and writes are rare;
otherwise its extra bookkeeping makes it slower than a plain `Mutex`. Measure before
switching. A goroutine holding `RLock` must not call `RLock` again while a writer may be
waiting: a pending writer blocks new readers, so that is a deadlock.

### Copying locks

A `sync.Mutex` (and `WaitGroup`, `Once`, `Cond`, `RWMutex`, atomic types) must not be
copied after first use: a copy is a **separate** lock with a snapshot of the state. The
classic ways to copy one by accident:

```go
func (c Counter) Get(k string) int { // value receiver: c is a copy, c.mu locks nothing
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.n[k]
}

for _, c := range counters { ... } // []Counter: each c is a copy
```

`go vet`'s **copylocks** check catches most of these:
`Get passes lock by value: Counter contains sync.Mutex`. Treat it as an error. Store
`[]*Counter`, use pointer receivers, and return `*T` from constructors.

### `sync.Once`, `OnceFunc`, `OnceValue`

`once.Do(f)` runs `f` exactly once, however many goroutines call it at the same time; every
caller returns only after `f` has finished. It's the right tool for lazily creating a
client or parsing a config on first use. Since Go 1.21 there are function wrappers, which
are usually neater:

```go
var loadConfig = sync.OnceValues(func() (*Config, error) {
	return parseConfig("/etc/app/config.yaml")
})

cfg, err := loadConfig() // the first call parses; every later call returns the same result
```

`OnceFunc(f)` returns a func that runs `f` once; `OnceValue(f)` and `OnceValues(f)` also
cache its result(s). If `f` panics, every call re-panics with the same value. A `sync.Once`
declared **inside** a function is a new `Once` on every call, which is a common way to make
"once" mean "every time".

### `sync.WaitGroup` and `WaitGroup.Go`

A `WaitGroup` counts outstanding tasks. The rules: `Add` **before** starting the goroutine
(never inside it, or `Wait` may run before the `Add`), `Done` exactly once per task, `Wait`
blocks until the count is zero. Go 1.25 added `wg.Go(f)`, which does all three: it adds
one, starts `f` in a goroutine, and marks it done when `f` returns. Prefer it in new code.

```go
var wg sync.WaitGroup
for _, h := range hosts {
	wg.Go(func() { check(h) })
}
wg.Wait()
```

A `WaitGroup` only waits; it doesn't collect errors or cancel anything. For that, see
`errgroup` (l04).

### `sync/atomic`

The atomic types (`atomic.Int64`, `atomic.Uint32`, `atomic.Bool`, `atomic.Pointer[T]`,
`atomic.Value`) give you single-variable operations that are indivisible and synchronised:
`Load`, `Store`, `Add`, `Swap`, `CompareAndSwap`. Use the **types**, not the older
functions (`atomic.AddInt64(&x, 1)`): with the types, every access is atomic by
construction, and an `atomic.Int64` is correctly aligned on 32-bit platforms.

Good uses: counters and gauges, a "closed" flag, swapping in a whole new immutable config
with `atomic.Pointer[Config]` (readers `Load` it with no lock). Bad use: anything where two
variables must change together. Two atomics are not one atomic; that's what a mutex is for.

```go
var cfg atomic.Pointer[Config]
cfg.Store(initial)
go func() {
	for newCfg := range reloads {
		cfg.Store(newCfg) // readers see the old or the new config, never half of each
	}
}()
c := cfg.Load() // in a request handler: no lock, no contention
```

### `sync.Map`

`sync.Map` is a concurrent map with `any` keys and values. It's optimised for two cases:
keys written once and read many times (a cache that only grows), and goroutines working on
disjoint sets of keys. For everything else, a plain `map` with a `Mutex` is simpler,
type-safe, and often as fast or faster. Its `LoadOrStore` is useful for "insert if absent",
but it doesn't stop two goroutines from both computing the value first.

### `sync.Cond`, rarely

`sync.Cond` lets goroutines wait for a condition on lock-protected state (`Wait`, `Signal`,
`Broadcast`). It can't be combined with `select`, so it can't be cancelled or timed out.
A channel (closed to broadcast) almost always does the job better. You'll meet it in
older code and in the standard library; you will rarely need to write it.

### Deduplicating concurrent work

A read-through cache has a classic failure: a popular key expires, a thousand requests miss
at the same moment, and all thousand call the backend (a **thundering herd** or **cache
stampede**). The fix is to let the first caller do the load and make the others wait for
its result. The shape:

1. Under the lock, check for a fresh value. Hit: return it.
2. Still under the lock, check whether a load for this key is **already in flight**. If so,
   remember it, unlock, and wait for it to finish (a closed channel is a perfect "it's
   done" broadcast; see l01).
3. Otherwise record a new in-flight load, unlock, **call the backend without holding the
   lock**, then lock again to store the result and remove the in-flight record, and wake
   the waiters.

The steps that matter: the check and the "I'll do it" record happen in **one** critical
section (no check-then-act gap), and the slow call happens **outside** it (so one slow key
doesn't block every other key). `golang.org/x/sync/singleflight` packages this pattern; in
the challenge you build it yourself.

## Try it

A racy counter, the race detector, and vet's copylocks check:

```bash
mkdir -p /tmp/synctry && cd /tmp/synctry && go mod init example.com/synctry
cat > main.go <<'EOF'
package main

import (
	"fmt"
	"sync"
)

type Counter struct {
	mu sync.Mutex
	n  int
}

func (c *Counter) Inc() { c.n++ } // forgot the lock

func (c Counter) Value() int { // value receiver: copies the mutex
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.n
}

func main() {
	var c Counter
	var wg sync.WaitGroup
	for range 1000 {
		wg.Go(func() { c.Inc() })
	}
	wg.Wait()
	fmt.Println("count:", c.Value())
}
EOF
go vet .
go run .
go run -race .
```

`go vet` reports `Value passes lock by value: example.com/synctry.Counter contains
sync.Mutex`. Plain `go run` may well print `count: 1000`: a race doesn't have to show up to
be there. `go run -race` prints `WARNING: DATA RACE` with two stacks, the write in `Inc` and
the other access (often more than one report), then `Found N data race(s)` and exit
status 66.

1. Lock in `Inc` and make `Value` a pointer receiver. Both tools go quiet.
2. Replace the mutex and `n` with an `atomic.Int64`. Which is simpler here? Which would you
   use if `Inc` also had to append to a slice?
3. Add `var get = sync.OnceValue(func() int { fmt.Println("init"); return 42 })` and call
   `get()` from 10 goroutines. How many times does `init` print?

`rm -rf /tmp/synctry` when done.

## Common mistakes

- **Reading shared state without the lock** "because it's only a read": still a data race
  if anyone writes.
- **`fatal error: concurrent map writes`** (or `concurrent map read and map write`): the
  runtime caught an unlocked map. It's not recoverable; the process dies.
- **Check-then-act across two critical sections**: no data race, still duplicate work.
- **Holding a lock during I/O**: one slow call stalls every goroutine that needs the lock.
- **Locking twice in one goroutine** (a method calling another method that also locks):
  the goroutine blocks forever.
- **Value receivers or copied structs with a mutex**: the lock protects nothing. `go vet`
  says `passes lock by value` or `assignment copies lock value`.
- **`wg.Add(1)` inside the goroutine**: `Wait` can return before the goroutine has even
  registered. Use `wg.Go`.
- **Two atomics updated "together"**: another goroutine can see one updated and not the
  other.
- **`time.Sleep` as synchronisation** in code or tests.

## Check yourself

1. What's the difference between a data race and a race condition? Which does `-race` find?
2. A goroutine sets `ready = true` (a plain `bool`) and another loops on `for !ready {}`.
   What does the memory model say about this, and what are two correct alternatives?
3. Why must a type that contains a `sync.Mutex` use pointer receivers, and which tool
   catches the mistake?
4. When is `sync.RWMutex` slower than `sync.Mutex`?
5. In a read-through cache, why must the "is a load already running?" check and the "I'm
   starting a load" record happen under the same lock, while the load itself happens
   outside it?
6. What does `wg.Go(f)` do, and which bug in hand-written `WaitGroup` code does it prevent?

<details>
<summary>Answers</summary>

1. A data race is unsynchronised concurrent access to one memory location with at least one
   write; a race condition is any timing-dependent bug, including ones where every access
   is locked. `-race` finds data races (in code paths that actually run during the test).
2. It's a data race: nothing orders the write before the read, so the loop may never see
   `true` (the compiler can hoist the read out of the loop) and the race detector will
   flag it. Use an `atomic.Bool`, or better, close a channel and have the other goroutine
   receive from it.
3. A value receiver gets a copy of the struct, including a copy of the mutex, so it locks a
   different lock from everyone else. `go vet` (copylocks) reports it.
4. When critical sections are very short or writes are frequent: `RWMutex` does more
   bookkeeping per operation, and readers and writers still serialise. It only wins with
   many concurrent readers holding the lock for a while.
5. If they were separate critical sections, two goroutines could both see "no load running"
   before either records one, and both would call the backend. The load itself is outside
   the lock so a slow backend call for one key doesn't block hits and loads for other keys.
6. It increments the counter, starts `f` in a new goroutine, and calls `Done` when `f`
   returns. It prevents calling `Add` inside the goroutine (where `Wait` can run first) and
   forgetting or doubling `Done`.

</details>

## Further reading

- *Learning Go*, 2nd ed. (Jon Bodner): ch. 12 ("When to use mutexes instead of channels",
  `sync.Once`/`OnceValue`, `WaitGroup`, atomics).
- *Concurrency in Go* (Katherine Cox-Buday): ch. 1 (race conditions, atomicity, critical
  sections) and ch. 3 (the `sync` package: `WaitGroup`, `Mutex`, `RWMutex`, `Cond`, `Once`,
  `Pool`).
- [The Go Memory Model](https://go.dev/ref/mem): read "Advice", "Synchronization" and
  "Incorrect synchronization".
- Package docs: [sync](https://pkg.go.dev/sync) (`Mutex`, `RWMutex`, `Once`, `OnceValue`,
  `WaitGroup.Go`, `Map`, `Cond`), [sync/atomic](https://pkg.go.dev/sync/atomic),
  [copylocks analyzer](https://pkg.go.dev/golang.org/x/tools/go/analysis/passes/copylock),
  [singleflight](https://pkg.go.dev/golang.org/x/sync/singleflight).
- [Data Race Detector](https://go.dev/doc/articles/race_detector).
