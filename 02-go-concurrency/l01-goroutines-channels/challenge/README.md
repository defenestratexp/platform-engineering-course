# l01 challenge: the log shipper that hangs, crashes and leaks

**Type:** break/fix. **Time:** 60-90 minutes.

## The ticket

> **OBS-311: log shipper unreliable since the "make it concurrent" change**
>
> `logship` tails our application logs, parses them, batches them and ships the batches to
> the log collector. Since the change that added parse and ship workers:
>
> - On the big nightly files it **hangs forever**. Small files are fine. CPU is idle while
>   it hangs.
> - About once a week it **crashes** with `panic: close of closed channel` or
>   `panic: send on closed channel`. Nobody can reproduce it on a laptop.
> - On quiet services, logs reach the collector **minutes late**, even though `MaxWait` is
>   set to 5 seconds. A partial batch should go out 5s after its first line arrives.
> - When the collector is down, the shipper **keeps sending every remaining batch** at it
>   instead of stopping at the first failure.
> - In the long-running sidecar mode, memory climbs after every collector outage and never
>   comes back. A heap profile shows thousands of goroutines parked in `logship`.
>
> The unit test passes. Please make it reliable.

The package is `logship` (module `example.com/logship`). The doc comments on `Lines`,
`Parse`, `Batch`, `Ship` and `Run` are the contract; the code doesn't keep it.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go vet ./...
go test -race ./...
go doc -all .
```

## Done when

- Every exported function does what its doc comment says, for any input size and any
  number of workers.
- Nothing ever blocks forever, panics, or races.
- After a consumer stops early (closes `done`), after a sink failure, and after a normal
  run, **no goroutine is left behind**.
- Exported names and signatures are unchanged. Standard library only.
- `gofmt -l .` lists nothing and `go vet ./...` is clean.
- `../verify.sh` exits 0. It needs the race detector (cgo and a C compiler); without them
  it exits 2.

`verify.sh` copies `work/` to a temporary directory, restores the original
`logship_test.go`, adds its own tests and runs them with `go test -race`. The hidden tests
feed tens of thousands of lines through 8 parse workers, trickle entries slowly into
`Batch`, make the sink fail part-way, close `done` mid-stream, and after each test compare
`runtime.NumGoroutine()` with the count before it. A test that hangs is reported as a
deadlock with the stacks of the stuck goroutines. To start over, delete `work/` and rerun
`./setup.sh`.

## Rules

- No AI assistance. `go doc`, the tutorial, and the Go memory model are your references.
- Reproduce each symptom with a test of your own **before** fixing it: a big input with
  several ship workers, a parse step with several workers under `-race -count=20`, a slow
  trickle into `Batch`, a sink that fails on its third call. Record in `MY-NOTES.md` what
  each one did before the fix.
- For the hang, get a goroutine dump (`go test -timeout 10s` prints one when it fires) and
  write down which goroutine was blocked on which line, and what it was waiting for.
- Don't edit `verify.sh`, `starter/`, or `logship_test.go`.
