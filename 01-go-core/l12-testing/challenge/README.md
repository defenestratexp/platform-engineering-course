# l12 challenge: tests that would catch the bug

**Type:** build to a contract (you write the tests). **Time:** 60-120 minutes.

The `canary` package decides whether a canary deployment gets promoted or rolled back. It
works. It has one test. Next quarter someone will "simplify" it, and the only thing standing
between that change and a bad rollout is the test suite you write today.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go test -cover ./...
go doc -all .
```

`work/` is a module, `example.com/canary`: `canary.go` (`Decide`, `Evaluate`), `http.go`
(`HTTPSource`), and `canary_test.go` with one test. **You write tests; you don't change
`canary.go` or `http.go`.** `verify.sh` puts the originals back before grading anyway.

## The package contract

Your tests should pin down every rule here. The package already follows them all.

**`Decide(baseline, canary Stats, p Policy) (Verdict, error)`**

1. Policy check first: `MinRequests < 0`, or `MaxErrorRateDelta` outside `0..1`, gives `Wait`
   and an error wrapping `ErrInvalidPolicy`.
2. Then each of `baseline` and `canary` is validated: a negative count, or more `Errors`
   than `Requests`, gives `Wait` and an error wrapping `ErrInvalidStats`. `Errors ==
   Requests` (every request failed) is valid.
3. If **either** deployment has fewer than `MinRequests` requests: `Wait`, no error. Exactly
   `MinRequests` is enough.
4. A deployment's error rate is `Errors / Requests`, or `0` when it has no requests.
5. If `canaryRate - baselineRate` is **greater than** `MaxErrorRateDelta`: `Rollback`.
   Otherwise (including exactly equal, and a canary that is *better* than the baseline):
   `Promote`.

**`Evaluate(ctx, src Source, baseline, canary string, p Policy) (Verdict, error)`**

1. Gets the stats of the deployment named `baseline` and of the one named `canary` from
   `src`, then returns `Decide(baselineStats, canaryStats, p)`.
2. If `src` fails for either deployment: `Wait`, and an error that wraps the source's error
   (so `errors.Is` finds it) and contains that deployment's name.

**`HTTPSource.Stats(ctx, deployment)`**

1. Sends `GET {BaseURL}/stats?deployment=NAME` with the name query-escaped, so any name
   arrives at the server intact, and the header `Accept: application/json`.
2. A `200` answer is decoded from JSON `{"requests": N, "errors": M}`; unknown fields are
   ignored. Any status other than `200` is an error whose message contains the status code.
   A body that isn't valid JSON is an error, and so is a failed request.

## Contract for your tests

- `gofmt -l` lists nothing, `go vet ./...` is clean, `go test -race ./...` passes on the real
  package, and statement coverage is **at least 80%**.
- **Mutation testing.** `verify.sh` makes a series of copies of the package, each with one
  small, plausible bug that breaks one of the rules above. Your tests must **fail** on every
  one of them. When one survives, `verify.sh` names the rule it broke.
- Standard library only (`testing`, `net/http/httptest`, and so on).

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS
```

## Rules

- No AI assistance. `go doc testing`, `go doc net/http/httptest`, `go help testflag` and the
  tutorial are your references.
- Write your tests from the contract **before** you run `verify.sh` the first time. Record
  your first score in `MY-NOTES.md` (how many mutants survived), then which tests you added
  for each survivor.
- Don't edit `verify.sh`, `starter/`, or the package files.
- A test that only exists to fail on a mutant ("if this line says >= ...") isn't the point
  and won't work anyway: you can't see the mutated code from a test. Test behaviour.
