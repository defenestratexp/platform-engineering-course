# l01 challenge: the disk alert that lies

**Type:** break/fix. **Time:** 30-60 minutes.

## The ticket

> **DISK-212: disk alerts are wrong in four different ways**
>
> Since we moved the disk check onto the new `diskcheck` package:
>
> - every volume shows **0% used** in the alert text, including `/var`, which is clearly full;
> - the thin-provisioned pool (it reports more used than its size) shows
>   **an absurd number of bytes free**;
> - the dashboard renders any volume over a couple of GiB with a **negative size**, and some
>   sizes crash the check outright;
> - mount points with accented or CJK names show **garbage characters** (`�`) when they're
>   shortened for the dashboard;
> - a new volume nobody configured yet came up as **CRITICAL** and paged the on-call.
>
> Also, CI won't even get to the tests: `go vet` fails.

The intended behaviour is written in the doc comments in `diskcheck.go`. They are the
contract; the code doesn't meet it.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go vet ./...      # the first thing CI sees
go test ./...
go doc -all .     # the contract, as a user of the package reads it
```

## Done when

- `gofmt -l .` lists nothing and `go vet ./...` is clean.
- Every exported function does what its doc comment says, for every input of its type,
  including the edges: zero totals, `used` larger than `total`, the largest `uint64`,
  multi-byte characters.
- The exported names and signatures are unchanged. Standard library only.
- `../verify.sh` exits 0.

`verify.sh` copies `work/` to a temporary directory, restores the original
`diskcheck_test.go`, adds **its own test cases** against the exported API, and runs gofmt,
vet and `go test -race`. The visible tests don't cover everything: read the doc comments.
To start over, delete `work/` and rerun `./setup.sh`.

## Rules

- No AI assistance. `go doc`, the Go spec and the lesson are your references.
- Fix one symptom at a time and re-run the tests after each. Note in `MY-NOTES.md` which line
  caused which symptom.
- Write at least one test of your own for each bug before you fix it (in a new `_test.go`
  file).
- Don't edit `verify.sh`, `starter/`, or `diskcheck_test.go`.
