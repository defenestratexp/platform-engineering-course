# l07 challenge: the `collect` package

**Type:** build to a contract. **Time:** 45-90 minutes.

Every inventory and reporting tool on the team has its own copy of "sum these", "keep the ones
where", "group by region" and "set of hostnames", one per element type. You're writing the
one generic version everyone can import. The tricky part isn't the bodies: it's choosing
constraints that accept every type they should and **reject** every type they shouldn't.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go vet ./...      # fails: the starter's Number constraint is too narrow
go test ./...
```

The starter has every function and method stubbed with placeholder constraints. Change the
constraints and the bodies; keep the names, the type parameter lists' order, and the regular
parameters and results as shown below.

## Contract

**`Number`** is a constraint satisfied by every integer type (`int`, `int8` ... `int64`,
`uint`, `uint8` ... `uint64`, `uintptr`) and both float types, **and** by any defined type whose
underlying type is one of those (`type Millis int64`, `type Ratio float32`). Nothing else:
not strings, not bools, not complex numbers.

| Function | Behaviour |
|---|---|
| `Sum[T Number](xs []T) T` | the sum; 0 for an empty or nil slice |
| `Map[T, U any](xs []T, f func(T) U) []U` | `f` applied to each element, same order, `len(xs)` results |
| `Filter[T any](xs []T, keep func(T) bool) []T` | the elements where `keep` is true, in order. Never modifies `xs`, and the result shares no memory with it |
| `GroupBy[T any, K comparable](xs []T, key func(T) K) map[K][]T` | elements grouped by `key`, each group in input order; never nil |
| `MaxOf[T ...](xs []T) (T, bool)` | the largest element and true; the zero value and false for an empty or nil slice. Works for any ordered type (integers, floats, strings, and types defined on them), and only those |

**`Set[T ...]`**, a set of any type that can be compared with `==` (and only those). The
type parameter's constraint must reject slices, maps and functions at compile time.

| | Behaviour |
|---|---|
| zero value | `var s collect.Set[string]` is an empty set, ready to use |
| `NewSet[T ...](items ...T) *Set[T]` | a set holding `items` (duplicates collapse) |
| `(s *Set[T]) Add(items ...T)` | adds each item |
| `(s *Set[T]) Has(v T) bool` | membership |
| `(s *Set[T]) Remove(v T)` | removes `v`; no-op if absent |
| `(s *Set[T]) Len() int` | number of elements |
| `(s *Set[T]) Union(other *Set[T]) *Set[T]` | a **new** set with both sets' elements; neither input changes, and the result shares no storage with them |
| `Sorted[T ...](s *Set[T]) []T` | the elements in ascending order, for sets of ordered types only |

**Also:** `gofmt -l` lists nothing, `go vet ./...` is clean, standard library only (`cmp`,
`slices` and `maps` are welcome).

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS
```

`verify.sh` copies `work/` to a temporary directory, restores the original
`collect_test.go`, then:

1. compiles a handful of small programs that use `collect` with types the contract says must be
   **rejected** (for example `Sum` of strings, a set of slices). Each must fail to compile with
   a "does not satisfy" error;
2. adds **its own tests** that use your package with built-in and defined types;
3. runs gofmt, vet and `go test -race`.

To start over, delete `work/` and rerun `./setup.sh`.

## Rules

- No AI assistance. `go doc cmp`, `go doc slices`, `go doc maps`, the spec's section on type
  parameters, and the lesson are your references.
- Prove the rejections yourself before running `verify.sh`: write a throwaway `main` that calls
  `Sum([]string{"a"})` and read the compiler error.
- Don't edit `verify.sh`, `starter/`, or `collect_test.go`.
