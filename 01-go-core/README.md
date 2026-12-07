# 01 Go core ★

The Go language itself, as a platform engineer uses it: the types and data structures every
tool is built from, functions and `defer`, pointers and the garbage collector, methods and
interfaces, generics, errors, modules, the tooling, the parts of the standard library that ops
code lives in, and tests worth keeping. Module 02 (concurrency) and module 03 (building DevOps
tools) assume all of it.

The lessons explain **mechanisms**: what a slice header is, what an interface value contains,
when a deferred call's arguments are evaluated. The challenges are mostly **break/fix**: a
small package with the kind of bug that compiles, passes a quick test, and pages someone later
(a shared backing array, a shadowed `err`, a typed nil in an interface, a `defer` in a loop).
The rest are **build to a contract**, graded by hidden tests.

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [Types and declarations: zero values, `var` vs `:=`, constants and `iota`, conversions, strings vs bytes vs runes](l01-types-declarations/) | break/fix: a disk-alert package with wrapping, truncating and UTF-8 bugs | Go 1.25+ |
| l02 | [Composite types: arrays, slices, maps, structs](l02-composite-types/) | break/fix: a deploy-wave planner with aliasing, nil-map and comma-ok bugs | Go 1.25+ |
| l03 | [Control flow: blocks, shadowing, `if`, `for`, `range`, `switch`](l03-control-flow/) | break/fix: a rollout tool with a shadowed error, a `break` that doesn't, and loop-variable capture | Go 1.25+ |
| l04 | [Functions: multiple returns, closures, `defer`, call by value](l04-functions/) | break/fix: a maintenance job with a `defer`-in-loop file leak and a rollback that never runs | Go 1.25+, Linux |
| l05 | [Pointers: when to use them, nil, escape analysis and the GC](l05-pointers/) | build: a PATCH decoder that tells absent, `null` and zero apart | Go 1.25+ |
| l06 | [Methods and interfaces: receivers, method sets, embedding, nil interfaces, dependency injection](l06-methods-interfaces/) | break/fix: an alert dispatcher with a typed-nil error and copied locks | Go 1.25+, gcc (race detector) |
| l07 | [Generics: type parameters, constraints, `~`, `slices`/`maps`/`cmp`](l07-generics/) | build: a generic helpers package whose constraints must reject the wrong types | Go 1.25+ |
| l08 | [Errors](l08-errors/) | see the lesson | Go 1.25+ |
| l09 | [Modules, packages and imports](l09-modules-packages/) | see the lesson | Go 1.25+ |
| l10 | [Go tooling for real projects](l10-go-tooling/) | see the lesson | Go 1.25+ |
| l11 | [The standard library for ops work: `io`, `time`, `encoding/json`, `net/http`](l11-stdlib-for-ops/) | see the lesson | Go 1.25+ |
| l12 | [Writing tests that earn their keep](l12-testing/) | see the lesson | Go 1.25+ |
| l13 | [Reflection, `unsafe` and cgo: when not to](l13-reflect-unsafe-cgo/) | see the lesson | Go 1.25+ |

Order: l01-l07 build on each other and are best done in order. l08 (errors) needs l06
(interfaces). l09 and l10 can be read any time after
[f05](../00-fundamentals/f05-go-toolchain/). l12 is easier after l06 (fakes through
interfaces).

## Prerequisites

- [00 Fundamentals](../00-fundamentals/), especially **f05 Go toolchain** (modules, `go test`,
  `go vet`, `gofmt`, `go doc`). Every challenge here is a Go module graded the same way.
- Go 1.25 or newer. The challenges are tested on Linux with Go 1.27.
- For the race detector (`go test -race`, used by every challenge's grader when available and
  required by l06): cgo enabled (the default) and a C compiler such as `gcc`.

## How the challenges work

```bash
cd l02-composite-types/challenge
cat README.md     # the ticket or the contract
./setup.sh        # copies starter/ to work/ (git-ignored)
cd work
go vet ./... && go test ./...
#  ... fix or build, write your own tests, keep MY-NOTES.md ...
cd .. && ./verify.sh   # 0 = PASS, 1 = FAIL, 2 = not runnable (environment, not you)
```

Every `verify.sh` in this module:

1. copies `work/` to a temporary directory, so your files are never changed;
2. puts back the starter's own test files, so editing them doesn't help;
3. requires `gofmt -l` to list nothing and `go vet ./...` to be clean;
4. adds **hidden tests** that use only the package's exported API, and runs
   `go test -race` (without `-race` if cgo isn't available, except in l06).

The hidden tests check behaviour, never how you wrote it: any correct fix passes. Passing the
visible tests is necessary, not sufficient. Read the doc comments and the challenge README;
they are the contract.

Write some of your own tests before you run `verify.sh`, and note in `MY-NOTES.md` which edge
cases you found yourself and which the grader found for you.

## Further reading

- *Learning Go* (Jon Bodner), 2nd ed.: the chapter for each lesson is cited in its Further
  reading section.
- [The Go Programming Language Specification](https://go.dev/ref/spec),
  [Effective Go](https://go.dev/doc/effective_go),
  [Go FAQ](https://go.dev/doc/faq).
