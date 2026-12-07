# l08 challenge: the rollout triage

**Type:** build to a contract, plus break/fix. **Time:** 60-90 minutes.

## The ticket

> **OPS-2291** Rollout bot pages for everything, and sometimes for nothing
>
> The rollout bot is supposed to retry blips, fail bad releases quietly, and page only when a
> human is needed. In practice: a successful rollout last week printed
> `%!v(PANIC=Error method: ...)` and paged; a typo'd tag (`1.4.20` instead of `1.4.2`) paged
> instead of failing; a hook plugin with a bug crashed the whole bot halfway through a
> rollout; and an HTTP 503 from the registry produced a message with no image name in it.
> Also, nobody ever finished `triage.Classify`.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go test ./...     # fails
```

`work/` is a module, `example.com/rollout`, with three packages:

- `registry`: resolves `image:tag` to a digest over HTTP (`Client.Resolve`).
- `deploy`: `Rollout.Run` resolves the image once, then deploys it to each target in turn.
- `triage`: `Classify` turns an error into the action on-call should take. It's a stub.

`registry` and `deploy` have bugs. Fix them without changing their exported API (names,
signatures, struct fields, sentinel values): `verify.sh` calls them.

## Contract

### `registry` and `deploy`

1. When the registry answers 404, `Resolve`'s error wraps `registry.ErrNotFound`.
2. Any other non-200 answer gives an error that wraps a `*registry.HTTPError` carrying the
   status code.
3. If `Resolve` fails, `Rollout.Run` returns an error that still wraps the original cause
   *and* whose message contains the image reference as `image:tag` (e.g. `web:1.4.2`).
4. `Rollout.Run` returns exactly `nil` (a nil `error` interface) when every target succeeds.
5. A failing target does not stop later targets. Each target's error message contains the
   target's name.
6. If `PreHook` panics for a target, `Run` must not panic. That target is skipped (its
   `Apply` is not called), its error wraps `deploy.ErrHookPanicked` and its message contains
   the target's name and the value the hook panicked with (as `%v` formats it). The other
   targets still run.
7. A failed apply whose rollback also fails wraps `deploy.ErrRollbackFailed` (this already
   works; keep it working).

### `triage.Classify(err error) Class`

Severity order: `OK` < `Retry` < `Fail` < `Page`.

- `nil` is `OK`.
- Walk the error from the outside in, following `Unwrap() error`. At each error in the chain:
  - If it has `Unwrap() []error` (a join, or `fmt.Errorf` with several `%w`), its class is
    the **most severe** class of its children, each classified with these same rules (`nil`
    children are ignored). Stop.
  - **Page** if it is `deploy.ErrRollbackFailed` or `deploy.ErrHookPanicked`, or a
    `*registry.HTTPError` with status 401 or 403.
  - **Fail** if it is `registry.ErrNotFound`, or a `*registry.HTTPError` with any other 4xx
    status except 408 and 429.
  - **Retry** if it is `context.DeadlineExceeded`, or has a `Timeout() bool` method that
    returns true, or is a `*registry.HTTPError` with status 408, 429 or 5xx.
  - Otherwise go on to the next error in the chain.
- If the chain ends without a decision, the error is unknown: **Page**.

So a rollout where one target got a 503 and another a 401 is `Page`, and one where every
failure was a 503 is `Retry`.

### Also

- `gofmt -l` lists nothing; `go vet ./...` is clean; `go test -race ./...` passes.
- Standard library only.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS
```

`verify.sh` copies `work/` to a temporary directory, restores the starter's `_test.go` files,
adds its own tests (through the exported API only), and runs gofmt, vet and
`go test -race`. To start over, delete `work/` and rerun `./setup.sh`.

## Rules

- No AI assistance. `go doc errors`, `go doc fmt.Errorf`, the tutorial and the standard
  library source are your references.
- Find each `registry`/`deploy` bug from a failing test or a test you wrote, not by guessing.
  Write the symptom, the cause and the fix for each in `MY-NOTES.md`.
- Don't edit `verify.sh` or `starter/`. Put extra tests in new `_test.go` files.
