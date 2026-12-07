# l07 Generics: type parameters and constraints

By the end you can write generic functions and types, pick the narrowest constraint that
works (`any`, `comparable`, `cmp.Ordered`, a method interface, or your own type set), explain
what `~` does and why library constraints need it, use the generic `slices`, `maps` and `cmp`
packages instead of hand-written loops, and say when generics are the wrong tool.

## Why it matters on a platform team

Platform tools are full of the same few operations over different element types: sum the bytes
or the milliseconds, filter the hosts or the pods, group by region or by namespace, dedupe
names or image digests. Before Go 1.18 you copied the loop for each type or used `any` and type
assertions that could panic at run time. Modern Go code, including client-go helpers and the
standard library's `slices` and `maps`, is generic, and reading it requires this lesson. So does
`type Region string`: a constraint without `~` quietly refuses every such defined type.

## Concepts

### The problem generics solve

Without type parameters, a function that works on "a slice of any number" has three bad
options:

- one copy per type (`SumInts`, `SumFloat64s`, `SumDurations` ...);
- take `[]any` and type-assert each element: compiles for anything, panics at run time on the
  wrong type, and forces callers to convert their slices;
- reflection: slow and unchecked.

**Type parameters** let you write one implementation and keep the compiler checking that every
call uses consistent, suitable types.

### Generic functions

```go
func Filter[T any](xs []T, keep func(T) bool) []T {
	var out []T
	for _, x := range xs {
		if keep(x) {
			out = append(out, x)
		}
	}
	return out
}

webHosts := Filter(hosts, func(h Host) bool { return h.Role == "web" })
```

- The **type parameter list** `[T any]` goes between the name and the regular parameters.
  `T` is the **type parameter**; `any` is its **constraint**.
- At the call, the compiler **infers** `T` from the arguments (`hosts` is a `[]Host`, so `T` is
  `Host`). You can also give it explicitly: `Filter[Host](hosts, keep)`.
- Several type parameters are fine: `func Map[T, U any](xs []T, f func(T) U) []U`.
- Inference only works from **arguments**. If a type parameter appears only in the result
  (`func Zero[T any]() T`), every call must spell it out: `Zero[int]()`.

### Constraints are interfaces

A constraint says which types may be used for `T`, and therefore which operations the body may
use on values of type `T`.

| Constraint | Allows | Body may use |
|---|---|---|
| `any` | every type | assign, pass, return, store; nothing else |
| `comparable` | types that support `==` (no slices, maps, funcs) | `==`, `!=`, map keys |
| `cmp.Ordered` | integers, floats, strings, and types defined on them | `<`, `>`, `<=`, `>=`, `==` |
| `fmt.Stringer` (any method interface) | types with those methods | calling the methods |
| a **type set** you write | the types you list | operators valid for **all** of them |

Writing your own type set:

```go
type Number interface {
	~int | ~int8 | ~int16 | ~int32 | ~int64 |
		~uint | ~uint8 | ~uint16 | ~uint32 | ~uint64 | ~uintptr |
		~float32 | ~float64
}

func Sum[T Number](xs []T) T {
	var total T
	for _, x := range xs {
		total += x // allowed: + works for every type in the set
	}
	return total
}
```

The body can use an operator only if it works for **every** type in the set. `%` would be
rejected here because it doesn't work on floats. Constants are checked the same way: with
`int8` in the set, `total + 100` compiles but `total + 1000` doesn't, because 1000 doesn't fit
in an `int8`.

Interfaces that contain type terms (`int | float64`) can **only** be used as constraints, not as
the type of a variable, field or parameter.

### `~`: underlying types

A plain term `int64` matches exactly `int64`. The term **`~int64`** matches every type whose
**underlying type** is `int64`, which includes defined types:

```go
type Millis int64

type Strict interface{ int64 }
type Loose interface{ ~int64 }

func A[T Strict](x T) {}
func B[T Loose](x T) {}

A(Millis(5)) // error: Millis does not satisfy Strict (possibly missing ~ for int64 in Strict)
B(Millis(5)) // fine
```

The compiler's hint, "possibly missing ~", is nearly always right. Platform code is full of
defined types (`type Region string`, `type Port uint16`, `type ProjectID string`) precisely to
stop mix-ups, and a constraint without `~` refuses all of them. Library constraints should use
`~` unless there's a specific reason not to; `cmp.Ordered` does.

### The zero value of `T`

You can't write `return nil` for an unknown `T` (it isn't valid for `int` or a struct). Declare
a variable and return it; it holds `T`'s zero value, whatever `T` is:

```go
func MaxOf[T cmp.Ordered](xs []T) (T, bool) {
	if len(xs) == 0 {
		var zero T
		return zero, false
	}
	return slices.Max(xs), true
}
```

Pair it with a `bool` (comma-ok) so callers can tell "empty" from "the max was the zero value".

### Generic types

Types can have type parameters too:

```go
type Set[T comparable] struct {
	m map[T]struct{}
}

func (s *Set[T]) Add(v T) {
	if s.m == nil {
		s.m = map[T]struct{}{}
	}
	s.m[v] = struct{}{}
}

func (s *Set[T]) Has(v T) bool {
	_, ok := s.m[v] // reading a nil map is fine
	return ok
}

regions := &Set[Region]{}
```

- The constraint (`comparable`) is required because `T` is a map key. With `any`, the compiler
  says `invalid map key type T (missing comparable constraint)`.
- Methods repeat the type parameter in the receiver (`*Set[T]`) but **can't declare new type
  parameters of their own**. Something like `func (s *Set[T]) Map[U any](...)` is not allowed;
  write a top-level function instead.
- A method can't narrow `T` either. A `Sorted` operation that needs `cmp.Ordered` while the set
  only needs `comparable` must be a function: `func Sorted[T cmp.Ordered](s *Set[T]) []T`.
- Lazily creating the map in `Add` makes the zero `Set` usable, the same "useful zero value"
  idea as l01.

### `comparable` has a hole

Interface types satisfy `comparable`, because interfaces support `==`. But comparing two
interface values whose dynamic types are slices **panics at run time**
(`runtime error: comparing uncomparable type []string`), and so does using one as a map key
(`runtime error: hash of unhashable type []string`). So `Set[any]` compiles, and adding a
`[]string` to it panics. Concrete slice, map and func types are rejected at compile time:
`[]int does not satisfy comparable`.

### The standard library already did it

Since Go 1.21, before writing a helper, check these:

- **`slices`**: `Contains`, `Index`, `Equal`, `Sort`, `SortFunc`, `Sorted` (from an iterator),
  `Max`, `Min`, `Reverse`, `Compact`, `Insert`, `Delete`, `DeleteFunc`, `Clone`, `BinarySearch`.
- **`maps`**: `Keys`, `Values` (iterators), `Clone`, `Copy`, `Equal`, `EqualFunc`,
  `DeleteFunc`.
- **`cmp`**: `Ordered`, `Compare(a, b)` (-1, 0, +1), `Less`, `Or` (first non-zero value).

```go
slices.SortFunc(hosts, func(a, b Host) int {
	return cmp.Or(
		cmp.Compare(a.Region, b.Region),
		cmp.Compare(a.Name, b.Name),
	)
})
names := slices.Sorted(maps.Keys(byName))
```

### When not to use generics

- **When an interface describes the behaviour.** If the function only calls methods
  (`w.Write`, `r.Read`), take the interface. `func Copy(dst io.Writer, src io.Reader)` is better
  than `func Copy[W io.Writer, R io.Reader](dst W, src R)`.
- **When there's one type.** Write the plain function; generalise when the second type actually
  shows up.
- **For speed, without measuring.** Go doesn't generate a fully separate copy of a generic
  function for every type argument. It shares code between types with the same memory
  "shape" (all pointer types share one, for example) and passes a hidden dictionary, so a
  generic version of a tiny function can be slower than the interface version. Benchmark
  (`go test -bench . -benchmem`) before you change working code.
- **Rewriting stable `any`-based code** just because generics exist. Do it when you touch it for
  another reason and the types are known.

Go also deliberately leaves out operator overloading, type parameters on methods, variadic type
parameters and specialisation. If a design needs those, it's a sign to step back.

## Try it

```bash
mkdir -p /tmp/l07 && cd /tmp/l07 && go mod init example.com/l07
```

1. **First generic function.** Write `Filter` from above and call it with `[]int` and
   `[]string` without type arguments.
2. **Missing `~`.** Write `Sum` with `interface{ int | int64 | float64 }`, declare
   `type Millis int64`, and call `Sum([]Millis{1, 2})`. Read the error, then add `~`.
3. **Operators follow the set.** Add `return total % 2` to `Sum` and read the error. Add
   `~string` to the set and see what else stops compiling.
4. **Comparable.** Write `Set[T any]` with a map field and read the error. Fix it with
   `comparable`. Then try `Set[[]int]`, and `Set[any]` with `Add([]int{1})`.
5. **Inference.** Write `func Zero[T any]() T` and call `Zero()`. Then `Zero[int]()`.
6. **Stdlib.** Replace a hand-written "sort the keys of a map" loop with
   `slices.Sorted(maps.Keys(m))`.

`rm -rf /tmp/l07` when done.

## Common mistakes

- **`any` where `==` is needed**: `invalid operation: ... (incomparable types in type set)`. Use
  `comparable` or narrower.
- **Type sets without `~`**: every defined type is rejected with "possibly missing ~".
- **Constraints that are too wide** (`any` for a sum, or strings in a numeric set): the body
  won't compile, or worse, it compiles for types where the result is meaningless.
- **`return nil` for a type parameter**: use `var zero T`.
- **Expecting inference from the return type only**: give the type arguments.
- **Trying to add type parameters to a method**: use a function.
- **Assuming `comparable` means "can never panic"**: interfaces satisfy it.
- **Reaching for generics when an interface or a plain function is clearer.**

## Check yourself

1. What does `~` mean in `~int | ~float64`, and what breaks without it?
2. In a generic `Pop() (T, bool)`, what do you return when the stack is empty, and why not `nil`?
3. `func Convert[In, Out Number](x In) Out` is called as `Convert(5)`. Why doesn't it compile?
4. Why can't `Set[T]` have a `Sorted()` **method** that needs `T` to be ordered, when the set
   itself only requires `comparable`?
5. `Set[any]` compiles. How can using it still panic?
6. A colleague wants to change `func Process(r io.Reader)` to `func Process[R io.Reader](r R)`
   "for performance". What do you ask for?

<details>
<summary>Answers</summary>

1. `~T` matches every type whose underlying type is `T`. Without it only the exact predeclared
   type matches, so defined types like `type Millis int64` are rejected ("does not satisfy ...
   possibly missing ~").
2. `var zero T; return zero, false`. `nil` isn't a valid value for many types (`int`, structs);
   a declared variable is always `T`'s zero value.
3. `Out` appears only in the result, so it can't be inferred from the arguments. Write
   `Convert[int, float64](5)`.
4. Methods can't add or tighten type parameters; the receiver's `T` has exactly the type's
   constraint. Write a top-level `func Sorted[T cmp.Ordered](s *Set[T]) []T`.
5. Interface types satisfy `comparable`, but `==` on two interface values holding slices (or
   maps, or funcs) panics at run time, for example when used as a map key.
6. A benchmark. Generic code isn't automatically faster in Go (shared code per shape plus
   dictionary lookups), and the interface version is the idiomatic one for behaviour-only
   parameters.

</details>

## Further reading

- *Learning Go* (Jon Bodner), 2nd ed.: ch. 8 (generics).
- Go tutorial: [Getting started with generics](https://go.dev/doc/tutorial/generics).
- Go blog: [An Introduction To Generics](https://go.dev/blog/intro-generics),
  [When To Use Generics](https://go.dev/blog/when-generics),
  [All your comparable types](https://go.dev/blog/comparable).
- The Go spec: [Type parameter declarations](https://go.dev/ref/spec#Type_parameter_declarations),
  [Type constraints](https://go.dev/ref/spec#Type_constraints),
  [General interfaces](https://go.dev/ref/spec#General_interfaces) (type sets and `~`),
  [Type inference](https://go.dev/ref/spec#Type_inference).
- Packages [`cmp`](https://pkg.go.dev/cmp), [`slices`](https://pkg.go.dev/slices),
  [`maps`](https://pkg.go.dev/maps).
