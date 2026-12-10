# l02 Composite types: arrays, slices, maps, structs

By the end you can predict `len` and `cap` after a series of `append`s, explain when two
slices share memory (and stop it), use maps without nil-map panics or "missing vs zero"
confusion, and choose between a struct and a map for a piece of data.

## Why it matters on a platform team

Inventories, label sets, batches of hosts, lists of findings: nearly everything a platform
tool handles is a slice, a map or a struct. The bugs here are quiet ones. A slice that shares
memory with another changes when you didn't touch it; a map lookup returns `0` for a key that
isn't there; a `nil` slice encodes as JSON `null` and breaks the UI that expected `[]`. None of
these fail to compile, and some only show up with a particular input size.

## Concepts

### Arrays: fixed size, part of the type

```go
var digest [32]byte          // sha256.Sum256 returns exactly this
ports := [3]int{80, 443, 8080}
grid := [...]string{"a", "b"} // [...] lets the compiler count: type is [2]string
```

The length is part of the type: `[3]int` and `[4]int` are unrelated types, and you can't write
one function that takes "any array". Arrays are values: assigning or passing one copies every
element. You'll rarely declare arrays yourself; their main job is being the storage underneath
slices.

### Slices: a view onto an array

A slice is a small value with three fields: a **pointer** to an element of a backing array, a
**length** (how many elements you can read) and a **capacity** (how many there are from the
pointer to the end of the backing array).

```go
var a []string               // nil slice: len 0, cap 0, a == nil
b := []string{}              // empty but not nil
c := []string{"web-1", "web-2"}
d := make([]string, 3)       // len 3, cap 3: three "" already in it
e := make([]string, 0, 100)  // len 0, cap 100: room to append 100 without reallocating
```

A nil slice and an empty slice behave the same for `len`, `range` and `append`. They differ in
two places: `s == nil`, and **JSON**, where `encoding/json` writes a nil slice as `null` and an
empty one as `[]`. If an API promises a list, make sure it is never nil.

Slices can't be compared with `==` (except to `nil`). Use `slices.Equal(a, b)`.

### `append` and growth

`append(s, x...)` writes after `len(s)`:

- If there is spare capacity, it writes into the **same backing array** and returns a slice
  with a bigger length.
- If not, it allocates a **new, bigger array**, copies the elements across, and returns a slice
  pointing at the new one. Capacity roughly doubles while small, then grows by about 25%.

That's why you must always use the result: `s = append(s, x)`. The old `s` still has the old
length (and possibly the old array).

A common trap: `make([]string, n)` followed by `append` gives you `n` empty strings *and then*
your values. If you're going to append, use `make([]string, 0, n)`.

```go
s := make([]int, 0, 2)
s = append(s, 1)   // len 1 cap 2
s = append(s, 2)   // len 2 cap 2, same array
s = append(s, 3)   // len 3 cap 4, NEW array
```

### Slicing shares memory

`s[lo:hi]` makes a new slice header over the **same** backing array. No elements are copied.
Its length is `hi-lo` and its capacity runs to the end of the original's capacity.

```go
hosts := []string{"a", "b", "c", "d"}
first := hosts[:2]          // [a b], len 2, cap 4
first = append(first, "X")  // fits in cap: writes into hosts[2]
fmt.Println(hosts)          // [a b X d]   <- hosts changed
```

This is **aliasing**: two slices, one array. Writing an element through one is visible
through the other, and an `append` that fits in the capacity overwrites whatever came next.
Three ways to cut the link:

- **Full slice expression** `s[lo:hi:max]` sets capacity to `max-lo`. With
  `hosts[0:2:2]`, capacity is 2, so the next `append` must allocate a new array. Element writes
  are still shared, though, until that happens.
- **`copy(dst, src)`** copies `min(len(dst), len(src))` elements and returns the count.
  `dst := make([]string, len(src)); copy(dst, src)` gives a fully independent slice.
- **`slices.Clone(s)`** does the same in one call.

Rule of thumb: a function that returns parts of its input, or keeps a slice it was given, must
decide and **document** whether the result shares memory with the caller's slice. When in
doubt, copy.

`clear(s)` (Go 1.21) zeroes every element, keeping the length.

### Maps

```go
var m map[string]int            // nil map
counts := map[string]int{}       // empty, writable
sized := make(map[string]int, 500)  // size hint: avoids regrowth, not a limit
```

- **Reading** a nil map is fine (it acts empty). **Writing** to one panics:
  `panic: assignment to entry in nil map`. Struct fields and `var` declarations of map type
  start nil, so initialise before writing.
- A missing key reads as the value type's **zero value**. That makes counters easy
  (`counts[k]++` works on a new key), but it means you can't tell "absent" from "stored zero"
  with a plain read. Use **comma ok**:

  ```go
  n, ok := replicas["web"]
  if !ok {
  	n = defaultReplicas // not configured at all
  }
  // ok is true and n is 0: someone explicitly set 0
  ```

- `delete(m, k)` removes a key; it's a no-op if the key is missing or the map is nil.
- `len(m)` is the number of keys. `clear(m)` removes them all.
- Keys must be **comparable**: strings, numbers, bools, pointers, arrays and structs of
  comparable fields. Slices, maps and functions can't be keys.
- **Iteration order is random**, deliberately, and changes between runs (see l03).
- Maps aren't comparable with `==`; use `maps.Equal`. Copy one with `maps.Clone(m)` (which
  returns nil for a nil map) or `maps.Copy(dst, src)`.

A map value holds a reference to the hash table, so **assigning a map doesn't copy it**:

```go
defaults := map[string]string{"tier": "standard"}
merged := defaults          // same table
merged["tier"] = "gold"     // defaults["tier"] is now "gold" too
```

**Sets.** Go has no set type; use a map. `map[string]bool` reads naturally (`if seen[name]`).
`map[string]struct{}` stores no value at all (an empty struct takes zero bytes) and is what
you'll see in large or performance-sensitive code; check membership with comma ok.

### Structs

A struct groups named fields of different types:

```go
type Host struct {
	Name   string
	Role   string
	Port   uint16
	Labels map[string]string
}

h := Host{Name: "web-1", Role: "web"}   // keyed literal: others get zero values
var empty Host                           // all fields zero
```

Always use **keyed** literals. Positional ones (`Host{"web-1", "web", 443, nil}`) must list
every field in order and break the moment someone adds a field.

A struct is a value: assigning or passing it copies every field. But a field that is a slice
or a map copies only the *header*, so the copy and the original share that map.

Two structs can be compared with `==` only if every field type is comparable. `Host` above is
**not** comparable, because of the map. You'd get
`invalid operation: a == b (struct containing map[string]string cannot be compared)`.

**Anonymous structs** are struct types without a name, for one-off shapes. You'll write them
constantly in table-driven tests:

```go
for _, tt := range []struct {
	in   string
	want int
}{
	{"web-1", 1},
	{"db-12", 12},
} { ... }
```

**Struct or map?** If you know the keys when you write the code (`Name`, `Role`, `Port`), use a
struct: the compiler checks field names and types, and the type documents itself. Use a map
only when the keys come from data (labels, counts per host).

### Strings are slices of bytes, read-only

Indexing and slicing a string work in bytes, as l01 showed, and a substring shares memory with
the original string. Because strings are immutable, that sharing is never visible. To build up
a string piece by piece use `strings.Builder`, not repeated `+=`.

## Try it

```bash
mkdir -p /tmp/l02 && cd /tmp/l02 && go mod init example.com/l02
```

1. **Growth.** Start with `var s []int` and append 0..20 in a loop, printing
   `len(s), cap(s)` after each. Note where capacity jumps.
2. **Aliasing.** Run the `hosts` / `first` example above. Then change `hosts[:2]` to
   `hosts[:2:2]` and run it again. Then, with the full slice expression, set `first[0] = "Z"`
   *before* appending and print `hosts`. Explain all three results.
3. **`make` then `append`.** `s := make([]string, 3); s = append(s, "x")`. Print
   `len(s)` and `%q`.
4. **JSON.** Marshal `struct{ Hosts []string }` with `Hosts` nil, then `[]string{}`. Compare.
5. **Nil map.** `var m map[string]int; fmt.Println(m["x"]); m["x"] = 1`. Read the panic.
6. **Comma ok.** Build `map[string]int{"web": 0}` and print both forms of lookup for `"web"` and
   `"db"`.
7. **Comparison.** Try `==` on two `Host` values, then remove the `Labels` field and try again.

## Common mistakes

- **Returning subslices of an input** (`batches = append(batches, items[i:j])`): every batch
  shares the caller's array. An `append` to one batch overwrites the start of the next.
- **Filtering "in place" by accident** (`out := in[:0]`): a well-known trick that reuses the
  input's memory. It's only correct when the caller agreed to lose the input.
- **Not using `append`'s result**, or appending inside a function and expecting the caller's
  slice to grow (it can't; its length is a copy).
- **Writing to a nil map**: `assignment to entry in nil map`. Initialise with `{}` or `make`.
- **Treating a missing key as zero** when zero is meaningful (`replicas: 0`): use comma ok.
- **"Copying" a map by assignment**: both names point at one table.
- **nil vs empty in JSON**: `null` where a client expects `[]`.
- **Positional struct literals**: break when a field is added.

## Check yourself

1. `s := make([]int, 2, 5)`. What do `len(s)`, `cap(s)` and `s` look like after
   `s = append(s, 7)`?
2. `a := []int{1, 2, 3, 4}; b := a[1:3]`. What are `len(b)` and `cap(b)`? After
   `b = append(b, 9)`, what is `a`?
3. How do you give a caller a sub-range of a slice that it can safely append to without
   affecting the original? Name two ways and say what each still shares.
4. What does reading `m["missing"]` from a `map[string]int` return, and how do you tell that
   apart from a stored 0?
5. Why does `var labels map[string]string; labels["team"] = "x"` panic, but reading
   `labels["team"]` doesn't?
6. Why can't a struct with a `[]string` field be a map key?

<details>
<summary>Answers</summary>

1. `len` 3, `cap` 5, `[0 0 7]`: `make` put two zeros in, and append writes after them.
2. `len(b)` is 2, `cap(b)` is 3 (from index 1 to the end of `a`'s array). The append fits in
   the capacity, so it writes into `a[3]`: `a` becomes `[1 2 3 9]`.
3. A full slice expression `s[lo:hi:hi]` (capacity = length, so the first append reallocates;
   element writes before that are still shared), or a copy (`slices.Clone` or `make` + `copy`),
   which shares nothing.
4. `0`. Use `v, ok := m["missing"]`; `ok` is false only when the key is absent.
5. The variable is a nil map: there is no hash table to write into. Reads from a nil map are
   defined to return the zero value.
6. Map keys must be comparable with `==`, and slices aren't comparable, so neither is a struct
   containing one.

</details>

## Further reading

- *Learning Go* (Jon Bodner), 2nd ed.: ch. 3 (composite types).
- Go blog: [Go Slices: usage and internals](https://go.dev/blog/slices-intro),
  [Arrays, slices (and strings): the mechanics of 'append'](https://go.dev/blog/slices),
  [Go maps in action](https://go.dev/blog/maps).
- The Go spec: [Slice types](https://go.dev/ref/spec#Slice_types),
  [Slice expressions](https://go.dev/ref/spec#Slice_expressions) (including full slice
  expressions), [Appending to and copying slices](https://go.dev/ref/spec#Appending_and_copying_slices),
  [Map types](https://go.dev/ref/spec#Map_types),
  [Comparison operators](https://go.dev/ref/spec#Comparison_operators).
- [Effective Go: Data](https://go.dev/doc/effective_go#data); packages
  [`slices`](https://pkg.go.dev/slices) and [`maps`](https://pkg.go.dev/maps).
