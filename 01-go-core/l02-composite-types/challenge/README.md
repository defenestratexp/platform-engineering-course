# l02 challenge: the deploy-wave planner

**Type:** break/fix. **Time:** 45-75 minutes.

## The ticket

> **DEPLOY-88: wave planner misbehaves (several reports, probably related)**
>
> 1. We append a canary host to wave 1 before rollout. Since then, **wave 2 starts with the
>    canary** and one real host is never deployed.
> 2. After we dedupe the inventory, the **original inventory list in the report is scrambled**.
> 3. For an empty inventory the API now returns `"hosts": null`; the UI expects `[]` and shows
>    an error page.
> 4. First run against a fresh inventory: `panic: assignment to entry in nil map`.
> 5. After rendering labels for one host with `tier=gold`, **every later host is gold too**.
> 6. We drained the `web` role by setting its replicas to `0`. It still runs 2.

The planner is the `waves` package. The doc comment on each function is the contract.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go test ./...
go doc -all .
```

## Done when

- Every exported function does what its doc comment says, for any input: nil and empty
  slices and maps, inputs with spare capacity, callers that append to or edit what you
  returned, callers that edit their own input afterwards.
- Exported names and signatures are unchanged. Standard library only.
- `gofmt -l .` lists nothing and `go vet ./...` is clean.
- `../verify.sh` exits 0.

`verify.sh` copies `work/` to a temporary directory, restores the original `waves_test.go`,
adds **its own test cases** against the exported API, and runs gofmt, vet and
`go test -race`. To start over, delete `work/` and rerun `./setup.sh`.

## Rules

- No AI assistance. `go doc`, the Go blog posts in the lesson and the spec are your references.
- Before you change a function, write a test that reproduces its ticket line. Then fix it.
- For each fix, write in `MY-NOTES.md` which memory was shared (or which map was nil) and why.
- Don't edit `verify.sh`, `starter/`, or `waves_test.go`.
