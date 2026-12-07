# l03 challenge: a job runner that stops when it's told to

**Type:** build to a contract (the starter runs jobs, but can't stop). **Time:** 90-120
minutes.

`jobrun` runs the nightly batch jobs: render config for each of a few hundred clusters,
validate it, apply it. Each job is a chain of **stages**; every item passes through every
stage in order, each stage runs several workers, and the stages run at the same time,
connected by channels.

The incident review for last week's bad change said:

- The operator pressed Ctrl-C (the CLI cancels the context Run gets) and the job **kept
  applying for four more minutes**.
- When the validate stage failed, `Run` returned the error, but the apply workers **kept
  going in the background**, and the stage's `Close` (which deletes the scratch directory)
  ran while they were still writing to it.
- The error said `context canceled`, not *why*.
- Our trace IDs disappear inside the stages.

Rewrite `Run` so it keeps its contract.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go test -race ./...
go doc -all .
```

`work/` is a module, `example.com/jobrun`: `jobrun.go` (types and a `Run` that works only
when nothing goes wrong) and `jobrun_test.go`.

## Contract

The doc comment on `Run` is the contract. In short:

- **Success**: results in the order of the input items, each through every stage in order.
- **Do's context** is derived from `Run`'s `ctx`: it carries the caller's values, and it is
  cancelled when the run stops.
- **A stage fails** (the first `Do` to return an error): `Run` returns a `*StageError`
  naming the stage and the **original input item**, wrapping `Do`'s error. Every other
  `Do`'s context is cancelled with that same `*StageError` as its `context.Cause`.
- **The caller cancels `ctx`, or its deadline passes**: `Run` returns
  `context.Cause(ctx)`. If `ctx` is already done when `Run` is called, no `Do` call is made.
- **Stopping**, for any reason: no stage starts a new `Do` call; `Run` returns **within
  100ms** (the test's `Do` functions honour their context); nothing `Run` started is still
  running once it returns.
- **Close**, if set, runs **exactly once per stage**, after that stage's last `Do` has
  returned, and before `Run` returns, on success and failure alike.
- Exported names and signatures stay as they are. Standard library only.

## Done when

- Your own tests cover a failure in a middle stage, a cancellation in the middle of a run,
  and a deadline.
- `gofmt -l .` lists nothing and `go vet ./...` is clean.
- `../verify.sh` exits 0. It needs the race detector (cgo and a C compiler); without them it
  exits 2.

`verify.sh` adds hidden tests. They run a 300-item, 3-stage job; fail a middle stage on one
item while another `Do` is blocked waiting on its context (and check what `context.Cause`
it saw); run a job against a 120ms deadline; call `Run` with a context that is already
cancelled; and run **30 rounds with random stage counts, worker counts and item counts,
cancelling at a random moment** in each. Every time, they measure how long `Run` took to
return after the stop, count `Do` calls that started after it, check `Close` ran once and
only after its stage's work, and compare `runtime.NumGoroutine()` before and after.

## Rules

- No AI assistance. `go doc context`, `go doc sync`, the tutorial and l01's pipeline rules
  are your references.
- Write down the starter's goroutines (who sends to whom, who closes what) in `MY-NOTES.md`
  **before** changing anything, and mark every place one of them can block forever.
- Don't edit `verify.sh`, `starter/`, or `jobrun_test.go`.
