# l03 Control flow: blocks, shadowing, `if`, `for`, `switch`

By the end you can find a shadowed variable that silently drops an error, write each of the
four `for` forms, explain what `range` gives you over slices, maps, strings, integers and
functions, use `switch` without being surprised by `break`, and say exactly what changed for
loop variables in Go 1.22.

## Why it matters on a platform team

Pollers, retry loops, config loaders and report generators are all loops and branches. The
bugs in them have a pattern: an `err` that was checked but was the wrong `err`, a `break`
that left the `switch` but not the loop (so the tool polls for ten minutes after the service
came up), output whose order changes every run (so every diff in Git or Argo CD is noise).
They compile, often pass a quick test, and fail in production.

## Concepts

### Blocks and scope

A **block** is a region where names live. They nest:

1. the **universe** block: predeclared names like `int`, `true`, `nil`, `len`, `error`;
2. the **package** block: top-level `var`, `const`, `type`, `func`;
3. the **file** block: the names of imported packages;
4. each function, and inside it every `{ }`, and every `if`, `for` and `switch` (including
   their init statements) and every `case`.

Inner code sees every name from the blocks around it.

### Shadowing

Declaring a name in an inner block that already exists in an outer block creates a **new
variable**. The outer one isn't changed; it's just hidden until the inner block ends.

```go
err := connect()
if err == nil {
	conn, err := dial()  // NEW err (and new conn), scoped to this if block
	_ = conn
	_ = err
}
// here err is still connect()'s result; dial()'s error is gone
```

The usual cause is `:=`. It declares every name on its left that isn't **already declared in
the current block**, and needs at least one new name to be legal. Inside an inner block, that
means it quietly makes fresh copies of outer names. The fix is to declare what's new and
assign with `=`:

```go
var data []byte
data, err = os.ReadFile(p) // assigns to the outer err
```

The worst version is in a loop that tries to remember the first failure: the error is set on
the shadow, the loop `break`s, and the function returns the outer `err`, which is `nil`. The
caller is told everything worked.

You can shadow package names and predeclared identifiers too:

```go
func render(len int) string {
	strings := []string{"a"}   // hides the strings package for the rest of the function
	return strings.Join(...)   // strings.Join undefined (type []string has no field or method Join)
}
```

`len`, `true`, `nil` and `error` are not keywords (Go has only 25), so they can be redefined.
Never do it. `go vet` does not report shadowing by default; the `shadow` analyzer
(`golang.org/x/tools/go/analysis/passes/shadow`) and linters such as `golangci-lint` can.

### `if`

```go
if v, ok := cache[key]; ok {
	return v
} else if len(key) > 64 {
	return ""
} else {
	// v and ok are visible here too
}
// v and ok are gone here
```

No parentheses around the condition; braces always required. The optional **init statement**
before the `;` declares variables that exist in the condition and in every branch of the
chain, and nowhere else. Use it to keep helper variables tightly scoped. It's also exactly
where shadowing happens: `if err := f(); err != nil` declares a new `err`, which is fine as
long as you don't need it afterwards.

Go style keeps the happy path at the left margin: handle the error or edge case, `return` or
`continue`, and carry on unindented.

### `for`: the only loop

```go
for i := 0; i < 3; i++ { }         // 1. C style: init; condition; post
for attempts < max { }             // 2. condition only (Go's "while")
for { }                            // 3. forever: must contain break or return
for i, v := range items { }        // 4. range
```

There's no `while` and no `do ... while`. A do-while is an infinite `for` whose last statement
is `if !cond { break }`.

`break` leaves the innermost `for`, `switch` or `select`. `continue` starts the next
iteration of the innermost `for`.

Every infinite loop in a tool needs a **bound**: a maximum number of attempts, a deadline, or a
context (module 02). An unbounded retry loop is how one broken service turns into a
self-inflicted outage on the API it keeps hammering.

### `range`

What `range` yields depends on what you range over:

| Over | First value | Second value |
|---|---|---|
| slice or array | index | **copy** of the element |
| string | **byte offset** of each rune | the `rune` (decoded UTF-8) |
| map | key | value (order is random) |
| channel | the value (only one) | |
| integer `n` (Go 1.22+) | 0 .. n-1 | |
| function iterator (Go 1.23+) | whatever the iterator yields | |

Details that matter:

- **The value is a copy.** `for _, h := range hosts { h.Port = 443 }` changes nothing. Write
  through the index: `hosts[i].Port = 443`.
- **Strings range by rune.** For `"aπb"` you get offsets 0, 1, 3, because `π` is two bytes.
  Invalid UTF-8 bytes come back as `U+FFFD` (`�`). A classic `for i := 0; i < len(s); i++`
  walks bytes instead.
- **Maps range in random order**, on purpose, and differently each time. The runtime picks a
  random starting point so nobody can depend on an order, and so an attacker can't predict
  hash collisions. Anything you print, write to a file, hash, or compare needs a defined order:
  sort the keys first.

  ```go
  for _, k := range slices.Sorted(maps.Keys(labels)) { // Go 1.23+
  	fmt.Printf("%s=%s\n", k, labels[k])
  }
  ```

  Beware: `fmt.Println(m)` prints maps with sorted keys, which can hide the bug while you test.
- **Range over an integer**: `for i := range 5` runs i = 0..4.
- **Range over a function** (Go 1.23+): a function of the form `func(yield func(K, V) bool)` is
  an **iterator**. `maps.Keys`, `slices.All` and friends return these (types `iter.Seq` and
  `iter.Seq2`). You'll mostly consume them; writing them comes later in the course.

### Loop variables and Go 1.22

Before Go 1.22, a `for` loop had **one** loop variable, updated on each iteration. A closure or
goroutine that captured it saw whatever value it held when the closure *ran*, which was
usually the last one:

```go
var fns []func() string
for _, h := range []string{"a", "b", "c"} {
	fns = append(fns, func() string { return h })
}
// before 1.22: every fns[i]() returns "c"
// 1.22 and later: "a", "b", "c"
```

Since Go 1.22, each iteration gets **its own** copy of the variables declared by the loop.
Which behaviour you get is decided per module by the **`go` line in `go.mod`**, not by the
toolchain you build with. A module that says `go 1.21` keeps the old semantics even when built
with Go 1.27. Old code fixed this with `h := h` inside the loop; you'll still see that line in
many codebases, and it's harmless.

### `switch`

```go
switch env := os.Getenv("ENV"); env {
case "prod", "production":
	replicas = 6
case "staging":
	replicas = 2
case "":
	// empty case: does nothing, no fall-through
default:
	return fmt.Errorf("unknown ENV %q", env)
}
```

- Cases are checked **top to bottom**; the **first** match runs; there is **no implicit
  fall-through**, so no `break` needed at the end of a case.
- A case can list several values. Each case is its own block.
- `fallthrough` runs the next case's body **without checking its condition**. You'll rarely
  want it.
- The **blank switch** has no expression; each case is a boolean condition. It's the clean
  replacement for a chain of related `if`/`else if`:

  ```go
  switch {
  case code == 429:
  	return "retry"
  case code >= 400 && code < 500:
  	return "client"
  }
  ```

  Because the first match wins, **order matters**: put the specific case (`429`) before the
  general range (`400-499`) it belongs to.

**`break` inside a `switch` leaves the switch, not the loop around it.** This is a real bug
class in pollers:

```go
for attempt := 1; attempt <= max; attempt++ {
	switch status() {
	case 200:
		break        // leaves the switch only; the loop polls again
	}
}
```

Fix it with a **label** on the loop, or by returning:

```go
poll:
	for attempt := 1; attempt <= max; attempt++ {
		switch status() {
		case 200:
			break poll   // leaves the loop
		}
	}
```

`continue label` works the same way for nested loops. (Type switches, `switch v := x.(type)`,
are in l06.)

### `goto`

It exists, with rules (you can't jump over a variable declaration or into a block). Labeled
`break` and `continue`, early `return` and `defer` cover nearly every case. You'll see `goto` in
some standard library parsers; you won't need to write it.

## Try it

```bash
mkdir -p /tmp/l03 && cd /tmp/l03 && go mod init example.com/l03
```

1. **Shadowing.** Write a function that sets `var err error`, then in an `if` block does
   `n, err := strconv.Atoi("x")` and uses `n`. Print `err` after the block. Then fix it with
   `=`.
2. **Package shadowing.** Declare `fmt := "x"` inside `main` and then call `fmt.Println`. Read
   the error.
3. **Map order.** Range over a map of ten keys and print them, five times in a loop. Then print
   the map with `fmt.Println`. Then do it sorted.
4. **Strings.** `for i, r := range "naïve ログ" { fmt.Println(i, string(r)) }`. Explain the
   offsets.
5. **Loop variables.** Build the `fns` example above. Run it. Change `go.mod` to `go 1.21`,
   run again. Change it back.
6. **break.** Write the poller above with a fake `status()` returning 503, 503, 200, 200... and
   count the calls. Then fix it with a label.
7. **Order of cases.** A blank switch with `case code >= 400 && code < 500` before
   `case code == 429`. What does 429 return?

`rm -rf /tmp/l03` when done.

## Common mistakes

- **`x, err := ...` in an inner block** when you meant to set the outer `err`. The error is
  checked on the shadow and lost.
- **`break` in a `switch` or `select` inside a loop**, expecting it to end the loop.
- **Specific cases after general ones** in a blank switch: the general one wins.
- **Ranging a map for output**: different order every run; flaky tests and noisy diffs.
- **Modifying the range value** instead of the element: `v.X = 1` changes a copy.
- **Byte loops over text**: `s[i]` is a byte, not a character.
- **Unbounded `for {}` retries**: always cap attempts or time.
- **Assuming Go 1.22 loop semantics** in a module whose `go.mod` says an older version.

## Check yourself

1. Outer `x := 10`. Inside an `if`: `x, y := 5, 20`. What's `x` after the `if`, and why does
   the line compile at all?
2. A `for` loop contains a `switch` whose case does `break`. What happens? Give two fixes.
3. Ranging over `"aπb"`, what indexes do you get, and why is one skipped?
4. Why is map iteration order random, and what do you do when output must be stable?
5. A closure built inside a `for range` loop prints the last element for every iteration.
   What two things could you check or change?
6. In `switch { case n > 0: ...; case n > 10: ... }`, when does the second case run?

<details>
<summary>Answers</summary>

1. Still 10. `:=` needs only one new name (`y`) to be legal, and because it's in a new block it
   declares a new `x` too, shadowing the outer one until the block ends.
2. Only the `switch` is left; the loop carries on. Label the loop and `break label`, or
   `return` from inside the case.
3. 0, 1, 3. `range` over a string yields the byte offset where each rune starts, and `π` is two
   bytes long in UTF-8.
4. The runtime randomises it deliberately so code can't depend on an order and to resist
   hash-flooding attacks. Collect the keys, sort them, and iterate the sorted keys.
5. The module's `go` directive (below 1.22 shares one loop variable across iterations): raise it,
   or copy the variable inside the loop (`h := h`) before capturing it.
6. Never. Every `n > 10` is also `n > 0`, and the first matching case wins.

</details>

## Further reading

- *Learning Go* (Jon Bodner), 2nd ed.: ch. 4 (blocks, shadows and control structures).
- The Go spec: [Blocks](https://go.dev/ref/spec#Blocks),
  [Declarations and scope](https://go.dev/ref/spec#Declarations_and_scope),
  [Short variable declarations](https://go.dev/ref/spec#Short_variable_declarations),
  [For statements](https://go.dev/ref/spec#For_statements),
  [Switch statements](https://go.dev/ref/spec#Switch_statements),
  [Break statements](https://go.dev/ref/spec#Break_statements).
- Go blog: [Fixing For Loops in Go 1.22](https://go.dev/blog/loopvar-preview),
  [Range Over Function Types](https://go.dev/blog/range-functions).
- [Effective Go: Control structures](https://go.dev/doc/effective_go#control-structures);
  packages [`maps`](https://pkg.go.dev/maps), [`slices`](https://pkg.go.dev/slices),
  [`iter`](https://pkg.go.dev/iter).
