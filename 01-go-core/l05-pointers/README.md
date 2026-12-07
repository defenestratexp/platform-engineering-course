# l05 Pointers: when to use them, nil, and what they cost

By the end you can read and write pointer code without guessing, predict whether a callee's
change reaches the caller, decide between returning a value, a pointer, or `(value, ok)`, model
"not set" vs "zero" in JSON, and explain what escape analysis and the garbage collector do with
your choices.

## Why it matters on a platform team

Kubernetes API types are full of pointers: `Replicas *int32` exists precisely so that "not set"
is different from `0`. Get that wrong in a controller or a PATCH handler and a harmless update
scales a deployment to zero. Shared pointers are also why client-go tells you never to modify
objects from an informer cache without `DeepCopy()`. And when a Go service in a pod gets
OOMKilled, the questions are about allocation and the garbage collector, which is where pointers
cost you.

## Concepts

### What a pointer is

A pointer holds the **address** of a value. Every pointer is the same size (8 bytes on 64-bit
machines), whatever it points to.

```go
n := 3
p := &n        // & takes the address: p has type *int
fmt.Println(*p) // * dereferences: reads n through p (3)
*p = 5          // writes n through p
fmt.Println(n)  // 5
```

- `*T` in a type means "pointer to T"; `*p` in an expression means "the value p points to".
- The zero value of a pointer is **`nil`**: it points at nothing. Dereferencing nil panics:
  `panic: runtime error: invalid memory address or nil pointer dereference`.
- There's no pointer arithmetic (outside the `unsafe` package, l13).
- `&Deployment{Image: "web:1"}` creates a struct and gives you its address in one step.
  `new(T)` returns a pointer to a zero `T`; it's rarely used.
- You can't take the address of a constant or literal: `&3` and `&"web"` don't compile. A tiny
  generic helper fixes that, because a function parameter is a variable:

  ```go
  func Ptr[T any](v T) *T { return &v }
  replicas := Ptr(0) // *int pointing at a 0
  ```

  Kubernetes ships exactly this as `ptr.To` in `k8s.io/utils/ptr`.

### Pointers and call by value

Go copies every argument (l04). A pointer argument is copied too, but the copy points at the
same value, so the callee can change the caller's data **through** it:

```go
func scaleTo(d *Deployment, n int) {
	d.Replicas = n   // same as (*d).Replicas = n: visible to the caller
}

func reset(d *Deployment) {
	d = &Deployment{} // changes only the local copy of the pointer: caller sees nothing
}
```

Consequences:

- A function can't make the caller's **nil** pointer non-nil. It only got a copy of the nil.
  Return the new value instead.
- To change what a pointer points at, write through it: `*d = Deployment{}`, not `d = ...`.
- A **pointer parameter signals "I may modify this."** A value parameter guarantees the caller's
  copy is untouched. That's the main reason to choose one or the other.

### When to use a pointer

Default to values. Use a pointer when:

1. **The function must modify the caller's value**, and returning a new value would be awkward
   (a method that updates a struct in place, `Scale(d, +1)`).
2. **The type holds state that must not be copied**: a `sync.Mutex`, a `bytes.Buffer`, an open
   file. These are always handled through pointers (`go vet` reports copied locks).
3. **"Not set" must differ from the zero value**, and this is a data or wire format: JSON,
   YAML, API objects. Outside wire formats, prefer `(value, ok bool)`, the comma-ok shape you
   already know from maps.
4. **The value is very large** (megabytes) and copying is measurably slow. This is rarer than
   people think; measure with a benchmark before deciding.

One standard library pattern goes the other way: `json.Unmarshal(data, &v)` takes a pointer
**to fill in**. It takes `any`, so it can't return your type, and letting the caller supply the
target means one variable can be reused across a loop. In your own APIs, construct and return
values instead of filling in pointers.

### Optional fields: nil vs zero

```go
type Patch struct {
	Replicas *int    `json:"replicas"`
	Image    *string `json:"image"`
}
```

`encoding/json` leaves a pointer field **nil** when the key is absent or `null`, and allocates
a value when the key is present, even if it's `0` or `""`. So:

| Body | `p.Replicas` |
|---|---|
| `{}` | `nil`: don't touch replicas |
| `{"replicas": null}` | `nil` |
| `{"replicas": 0}` | pointer to `0`: scale to zero |

A map of pointers, `map[string]*string`, does the same per key: a present key with `null` is a
nil value, which is a natural "delete this label".

Two `json.Decoder` settings make a strict endpoint: `DisallowUnknownFields()` turns a typo like
`"replcias"` into an error instead of a silent no-op, and checking that nothing follows the
first value rejects a body with two objects in it.

### Maps and slices are already reference-like

A map value is a pointer to the runtime's hash table, so passing a map lets the callee change
the caller's map: no `*map` needed, and almost never seen. That's also why **a map in a struct
is shared when the struct is copied**:

```go
a := Deployment{Labels: map[string]string{"tier": "gold"}}
b := a                    // copies the struct: b.Labels is the SAME map
b.Labels["tier"] = "free" // a.Labels["tier"] is now "free" too
```

A function that returns a "modified copy" of a struct with a map field must copy the map
(`maps.Clone`) or it will quietly modify its input.

A slice value is a small header (pointer, length, capacity), copied on every call. Element
writes go through the shared pointer; `append` changes only the callee's header (l02, l04).

When ranging over a slice of structs, the loop value is a copy. To update elements in place,
use the index:

```go
for i := range ds {
	ds[i] = Apply(ds[i], p)
}
```

### Stack, heap and escape analysis

Go puts values in one of two places:

- The **stack**: per goroutine, allocation is just moving a pointer, and everything in a
  function's frame disappears when it returns. Fast and free to clean up.
- The **heap**: shared, and cleaned up by the **garbage collector** (GC).

The compiler decides which, using **escape analysis**: if it can prove a value isn't used after
the function returns (not returned, not stored in something longer-lived, of known size), it can
stay on the stack. Otherwise it **escapes** to the heap. Returning `&local` is completely safe
in Go, unlike C, because the compiler moves `local` to the heap.

You can see its decisions:

```bash
go build -gcflags=-m ./...
# ./patch.go:12:15: moved to heap: v
# ./patch.go:20:13: ... argument does not escape
```

Why care? Every heap allocation is work for the GC, and pointer-heavy data is slow to scan and
scattered in memory. A `[]Host` is one contiguous block the CPU can stream through; a `[]*Host`
is a list of addresses pointing all over the heap. Idiomatic Go (values, slices of structs,
reusing buffers) is also the fast Go.

**Reducing garbage** in hot paths:

- Pre-size slices and maps (`make([]T, 0, n)`) so they don't regrow.
- Reuse buffers: read into one `[]byte` in a loop (`n, err := r.Read(buf)`, then use
  `buf[:n]`) instead of allocating each time.
- Return small structs by value; returning a pointer often forces a heap allocation.
- Measure with `go test -bench . -benchmem` (allocations per operation) before and after.

### GC knobs in containers

Two environment variables tune the collector:

- **`GOGC`** (default 100): how much the heap may grow past the live data before the next
  collection. Higher means less CPU spent on GC and more memory.
- **`GOMEMLIMIT`** (for example `900MiB`): a soft cap on the Go runtime's memory. As the heap
  approaches it, the GC works harder. It's soft: the runtime will exceed it rather than spend
  all its time collecting.

In a pod with a 1 GiB memory limit, setting `GOMEMLIMIT` to roughly 85-90% of the limit is a
common way to stop a Go service being OOMKilled by a burst, while keeping `GOGC` on so pauses
stay short. `GODEBUG=gctrace=1` prints a line per collection if you want to watch it.

## Try it

```bash
mkdir -p /tmp/l05 && cd /tmp/l05 && go mod init example.com/l05
```

1. **Basics.** Declare `n := 1; p := &n`, change `*p`, print `n`. Then `var q *int` and print
   `*q`. Read the panic.
2. **Reassign vs write through.** Write `func reset(p *int) { x := 0; p = &x }` and
   `func zero(p *int) { *p = 0 }`. Call both on `&n` and print `n` after each.
3. **JSON.** Define a struct with a `Replicas *int` field tagged `json:"replicas"` and unmarshal `{}`,
   `{"replicas":null}` and `{"replicas":0}`. Print whether the pointer is nil and, if not, its
   value. Repeat with a plain `int` field.
4. **Unknown fields.** Decode `{"replcias": 3}` with `json.Unmarshal`, then with a
   `json.Decoder` after `DisallowUnknownFields()`. Compare.
5. **Shared maps.** Copy a struct with a map field, change the copy's map, print the original.
6. **Escape analysis.** Write `func newHost() *Host { h := Host{}; return &h }` and
   `func hostValue() Host { return Host{} }`, then `go build -gcflags=-m .` and find the
   "moved to heap" line.

`rm -rf /tmp/l05` when done.

## Common mistakes

- **Dereferencing nil**: guard (`if d == nil { return errors.New(...) }`) or design so nil can't
  arrive.
- **Assigning to the pointer parameter** (`p = &x`) instead of through it (`*p = x`).
- **Plain value fields for optional input**: absent and zero become indistinguishable.
- **Copying a struct and forgetting its map/slice fields are shared**: the "copy" edits the
  original.
- **Updating the range variable** in `for _, d := range ds`: it's a copy.
- **Pointers "for performance"** on small structs: usually slower, because of heap allocation.
- **`[]*T` by default**: scattered memory, more GC work. Use `[]T` unless you need shared
  identity.
- **Mutating objects you got from a shared cache** (client-go informers): copy first.

## Check yourself

1. A function takes `p *int` and does `x := 10; p = &x`. The caller passed a pointer to its
   `n`. What is `n` afterwards? What should the function do instead?
2. Why does Kubernetes use `*int32` for `Replicas` instead of `int32`?
3. `json.Unmarshal` of `{"image": ""}` into a struct with `Image *string`: is `Image` nil?
4. `b := a` where `a` is a struct with a `Labels map[string]string` field. Is `b` a
   full copy?
5. What does `go build -gcflags=-m` tell you, and why would you care?
6. A Go service in a pod with a 2 GiB limit keeps getting OOMKilled under bursts. Which
   runtime setting would you look at, and what value would you start with?

<details>
<summary>Answers</summary>

1. Unchanged. The function reassigned its own copy of the pointer. It should write through the
   pointer, `*p = 10`, or return the new value.
2. So "not set" (nil, use the default) differs from an explicit `0` (scale to zero).
3. No. The key is present, so the decoder allocates a string and sets it to `""`. Only an absent
   key or `null` leaves it nil.
4. No. The struct's fields are copied, but the map field is a reference to the same hash table,
   so both structs share one map. Use `maps.Clone` for an independent copy.
5. The compiler's escape-analysis decisions: which values move to the heap and why. Heap
   allocations cost GC time and memory, so they matter on hot paths.
6. `GOMEMLIMIT`, set below the container limit to leave headroom: around `1800MiB`, keeping
   `GOGC` at its default.

</details>

## Further reading

- *Learning Go* (Jon Bodner), 2nd ed.: ch. 6 (pointers).
- The Go spec: [Pointer types](https://go.dev/ref/spec#Pointer_types),
  [Address operators](https://go.dev/ref/spec#Address_operators),
  [Calls](https://go.dev/ref/spec#Calls).
- [A Guide to the Go Garbage Collector](https://go.dev/doc/gc-guide) (GOGC, GOMEMLIMIT,
  escape analysis).
- [Effective Go: Allocation with new](https://go.dev/doc/effective_go#allocation_new) and
  [Pointers vs. values](https://go.dev/doc/effective_go#pointers_vs_values).
- Packages [`encoding/json`](https://pkg.go.dev/encoding/json) (`Decoder`,
  `DisallowUnknownFields`), [`runtime/debug`](https://pkg.go.dev/runtime/debug)
  (`SetMemoryLimit`).
