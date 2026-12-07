# f05 challenge: the `span` package

**Type:** build to a contract. **Time:** 45-90 minutes.

Retention settings, cache TTLs and token lifetimes are written by people, and people write
`14d`, not `336h`. Go's `time.ParseDuration` stops at hours. Your job is a small package that
handles days and weeks, strictly.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go test ./...     # fails: Parse and Format are stubs
go doc -all .     # the package documentation, as a user of it would read it
```

`work/` is a module, `example.com/span`, with:

- `span.go`: the package, with `Parse`, `Format` and `ErrInvalid` stubbed out;
- `span_test.go`, `example_test.go`: tests you must make pass (don't edit them; `verify.sh`
  uses the originals. Put your own tests in a new `_test.go` file);
- `cmd/spanconv/`: a small command that uses the package, for trying it by hand:
  `go run ./cmd/spanconv 1w2d`.

## Contract

**`func Parse(s string) (time.Duration, error)`**

- A span is one or more **components**. A component is one or more ASCII decimal digits
  (`0`-`9`; leading zeros allowed) followed by exactly one **unit**:
  `w` (7 days), `d` (24 hours), `h`, `m`, `s`. Units are lower case.
- Units appear from largest to smallest (`w d h m s`), each **at most once**. `1d12h` is
  valid; `12h1d` and `1h1h` are not.
- Nothing else is allowed: no empty string, no spaces or other whitespace anywhere, no
  signs, no fractions, no underscores, no other digits or letters.
- `0s`, `0d0h` and the like are valid and mean zero.
- If the result (or any component) wouldn't fit in a `time.Duration`, that's invalid too.
- Every error **wraps `ErrInvalid`** (so `errors.Is(err, span.ErrInvalid)` is true) and its
  message **contains the input quoted Go-style** (as `strconv.Quote` or `%q` would write it),
  so the caller's log line shows exactly what was rejected.

**`func Format(d time.Duration) string`**

- First truncate `d` toward zero to whole seconds.
- Zero (after truncating) is `"0s"`.
- Otherwise: components from largest to smallest, zero components left out, no separators:
  `9 days` → `"1w2d"`, `90 minutes` → `"1h30m"`, `3601 seconds` → `"1h1s"`.
- Negative durations get a leading `-` in front of the formatted absolute value. This must
  work for every `time.Duration`, including the most negative one.
- For every non-negative `d`: `Parse(Format(d))` returns `d` truncated to whole seconds.

**Also:**

- `gofmt -l` lists nothing; `go vet ./...` is clean.
- The module builds for other platforms (`GOOS=windows GOARCH=amd64`, `GOOS=linux GOARCH=arm64`).
- Standard library only.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS
```

`verify.sh` copies `work/` to a temporary directory, restores the original starter tests,
adds **more test cases of its own** (against the exported API only), and runs gofmt, vet,
the tests and two cross-compiles. Passing the visible tests is necessary, not sufficient:
read the contract, not just the tests. To start over, delete `work/` and rerun `./setup.sh`.

## Rules

- No AI assistance. `go doc`, `go help`, the standard library source and the tutorial are
  your references.
- Write some of your own table-driven test cases before you run `verify.sh`. Note in
  `MY-NOTES.md` which edge cases you thought of yourself and which `verify.sh` found.
- Don't edit `verify.sh` or `starter/`.
