# l03 challenge: the rollout tool that says yes to everything

**Type:** break/fix. **Time:** 45-75 minutes.

## The ticket

> **ROLL-301: rollout tool reports success when it shouldn't, and wastes time when it should
> be done**
>
> - Someone fat-fingered a path in the layered config list. The tool **didn't complain**: it
>   deployed with half the config. Same thing when a config file had a malformed line.
> - The readiness wait **keeps polling** after the service reports 200, until it runs out of
>   attempts. Rollouts take ten times longer than they should.
> - A `429 Too Many Requests` from the health endpoint **aborts the rollout** instead of being
>   retried.
> - The summary line at the end **changes order every run**, so the rollout log diff in review
>   is always noisy.
> - Every per-host health check **pings the same host**: the last one in the list.

The package is `rollout`. The doc comment on each function is the contract.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go test ./...
go doc -all .
```

`testdata/` has three small config files for trying `LoadConfig` by hand.

## Done when

- Every exported function does what its doc comment says, including every error path.
- Exported names and signatures are unchanged. Standard library only.
- `gofmt -l .` lists nothing and `go vet ./...` is clean.
- `../verify.sh` exits 0.

`verify.sh` copies `work/` to a temporary directory, restores the original `rollout_test.go`,
adds **its own test cases** against the exported API, and runs gofmt, vet and
`go test -race`. To start over, delete `work/` and rerun `./setup.sh`.

## Rules

- No AI assistance. `go doc`, the spec sections in the lesson, and the Go blog are your
  references.
- One ticket line at a time: reproduce it with a test first, then fix it, then re-run
  everything.
- There is more than one correct fix for the last ticket line. In `MY-NOTES.md`, say which
  you chose and what the other one is.
- Don't edit `verify.sh`, `starter/`, or `rollout_test.go`.
