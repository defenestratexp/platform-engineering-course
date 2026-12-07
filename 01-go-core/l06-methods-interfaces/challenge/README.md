# l06 challenge: the alert dispatcher nobody can test

**Type:** break/fix. **Time:** 45-90 minutes.

## The ticket

> **ALERT-140: alert dispatcher rejects everything, counts nothing, and can't be tested**
>
> - Since the last refactor, **every** alert is rejected. The log line is the odd part:
>   `alert rejected: <nil>`.
> - The per-host "sent" and "failed" counters on the dashboard are **always 0**. CI's `go vet`
>   step complains about the counter type too.
> - We want to unit-test `Dispatcher` with a fake sender, and wire in a plain function as a
>   sender in a couple of places. Neither compiles: `NewDispatcher` only takes the real
>   webhook sender, and `SenderFunc(f)` "does not implement Sender".
> - The status page calls `Get` on a counter that hasn't been created yet and **panics**.

The package is `alerting`. The doc comments are the contract. Two contract points the code
doesn't express yet:

- `NewDispatcher` must accept **any** `Sender` (the parameter type changes; the name doesn't).
- `SenderFunc(f)` must itself be a `Sender`.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go vet ./...
go test ./...
go doc -all .
```

## Done when

- Every exported function and method does what its doc comment says.
- A fake `Sender` (any type with a `Send(Alert) error` method) and a `SenderFunc` can both be
  passed to `NewDispatcher`.
- `Counter` and `Dispatcher` are safe for concurrent use: the tests run under the race
  detector.
- Exported names are unchanged, apart from `NewDispatcher`'s parameter type. Standard library
  only.
- `gofmt -l .` lists nothing and `go vet ./...` is clean.
- `../verify.sh` exits 0. It needs the race detector, so cgo and a C compiler (`gcc`); without
  them it exits 2.

`verify.sh` copies `work/` to a temporary directory, restores the original
`alerting_test.go`, adds **its own tests** (including a fake sender and concurrent
dispatches), and runs gofmt, vet and `go test -race`. To start over, delete `work/` and rerun
`./setup.sh`.

## Rules

- No AI assistance. `go doc`, the spec sections in the lesson, and the Go FAQ are your
  references.
- For the `<nil>` bug, write in `MY-NOTES.md` what an interface value contains and why this one
  isn't nil, before you fix it.
- Don't edit `verify.sh`, `starter/`, or `alerting_test.go`.
