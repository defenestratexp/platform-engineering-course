# l02 challenge: a cache that protects its backend

**Type:** build to a contract (the starter works for one goroutine only). **Time:** 60-120
minutes.

The fleet API answers "which zone, owner and tier is instance X?" from a metadata service
that takes 200ms and is rate limited. A teammate wrote a read-through cache in front of it.
It works in the unit test. In production, every handler goroutine shares one cache, and:

- the pod dies under load with `fatal error: concurrent map writes`;
- when a popular instance's entry expires, every request in flight at that moment calls the
  metadata service for the same key, and the service throttles the whole fleet API.

Make `cache.Cache` safe for concurrent use, and make concurrent misses for one key share a
single load. You write the deduplication yourself, with the standard library: no
`golang.org/x/sync/singleflight`.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go test ./...
go doc -all .
```

`work/` is a module, `example.com/cache`, with `cache.go` (a generic `Cache[K, V]`) and
`cache_test.go`.

## Contract

The doc comments in `cache.go` are the contract. In short:

- `Get(key)`: return a fresh cached value without calling the loader. A value loaded when
  the clock read `t` is fresh while the clock reads before `t + ttl`.
- On a miss, if a load for that key is **already running**, wait for it and return its
  result. Otherwise call the loader. **However many goroutines miss on one key at the same
  moment, the loader is called once** and they all get its value, or all get its error.
- Errors are never cached: the next `Get` after a failed load loads again.
- A slow load for one key never blocks `Get`, `Delete`, `Len` or `Stats` for **another**
  key.
- `Delete`, `Len` (keys with a fresh value) and `Stats` (`Hits + Misses` equals the number
  of `Get` calls that have returned; `Loads` the number of loader calls) are safe to call
  at any time.
- Exported names and signatures stay as they are. `New` and `NewWithClock` still return
  `*Cache[K, V]`.

## Done when

- `go test -race ./...` passes, including tests of your own that hammer the cache from many
  goroutines.
- `gofmt -l .` lists nothing and `go vet ./...` is clean (vet's copylocks check included).
- `../verify.sh` exits 0. It needs the race detector (cgo and a C compiler); without them it
  exits 2.

`verify.sh` adds hidden tests and runs everything twice with `-race`. They check expiry to
the nanosecond with a fake clock; start 50 goroutines on one missing key while the loader is
held, and require exactly one loader call; check a failed load is shared and then not
cached; hold one key's load and require other keys to stay fast; and run 64 goroutines over
16 keys requiring **exactly one load per key**, plus a stress test with expiry, deletes and
transient errors.

## Rules

- No AI assistance. `go doc sync`, `go doc sync/atomic`, the tutorial and the memory model
  are your references.
- Before writing any locking, write a test that shows the thundering herd: 50 goroutines,
  one key, a loader that counts its calls and waits on a channel. Record the count in
  `MY-NOTES.md`.
- Don't edit `verify.sh`, `starter/`, or `cache_test.go`.
