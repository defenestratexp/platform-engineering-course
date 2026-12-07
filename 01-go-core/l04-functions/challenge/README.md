# l04 challenge: the nightly sweep job

**Type:** break/fix. **Time:** 45-75 minutes.

## The ticket

> **OPS-517: nightly sweep job: several failures, one release**
>
> - On the big log hosts the line-count step dies with **`too many open files`**. On small
>   hosts it's fine.
> - Every step timing in the job log says **`took 0s`** (or a few hundred nanoseconds), even
>   for steps that clearly take minutes. CI also flags something in `go vet`.
> - Log lines from the prefixed logger look like `[db-1] [events 1200]: %!d(MISSING) rows`.
> - When the upgrade step fails, the hosts it drained are **left drained**: the undo steps
>   never run.
> - Retries on the second service in a run start at the **maximum delay**, and after enough
>   retries the job logs a **negative** delay.
> - `NewPolicy(Options{})` gives a policy with **0 attempts**, so nothing is ever retried.

The package is `sweep`. The doc comment on each function is the contract.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go vet ./...
go test ./...
go doc -all .
```

## Done when

- Every exported function does what its doc comment says. In particular, `CountLines` works
  under a low open-file limit, and `Apply` copes with steps that have no `Undo`.
- Exported names and signatures are unchanged. Standard library only.
- `gofmt -l .` lists nothing and `go vet ./...` is clean.
- `../verify.sh` exits 0.

`verify.sh` copies `work/` to a temporary directory, restores the original `sweep_test.go`,
adds **its own test cases** against the exported API (one of them lowers the open-file limit
for the test process, so it needs Linux), and runs gofmt, vet and `go test -race`. To start
over, delete `work/` and rerun `./setup.sh`.

## Rules

- No AI assistance. `go doc`, the spec sections in the lesson, and the Go blog are your
  references.
- Reproduce each ticket line with a test before you fix it. For the open-file bug, reproduce
  it from the shell too: `(ulimit -n 64; go test -run YourTest ./...)`.
- Don't edit `verify.sh`, `starter/`, or `sweep_test.go`.
