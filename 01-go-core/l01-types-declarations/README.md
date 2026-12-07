# l01 Types and declarations

By the end you can say what every built-in type holds before you assign anything to it, pick
between `var`, `:=` and `const` on purpose, predict what a numeric conversion does to a value
(including when it silently wraps), and explain why `len("é")` is 2.

## Why it matters on a platform team

Platform tools are mostly arithmetic on counts and sizes: bytes free, replicas wanted, ports,
quota left, seconds until a certificate expires. Go will happily compile code that divides two
integers and throws the fraction away, or subtracts two unsigned numbers and gets eighteen
quintillion. Those bugs don't crash; they page someone at 3 a.m. with a wrong number. Knowing
exactly what each type does is the cheapest defence.

## Concepts

### Zero values: nothing is uninitialized

Every variable in Go starts at its type's **zero value**, whether or not you assign one. There
is no "garbage" memory to read by accident.

| Type | Zero value |
|---|---|
| `bool` | `false` |
| all integer and float types | `0` |
| `string` | `""` (empty, not nil) |
| pointers, slices, maps, channels, functions, interfaces | `nil` |
| structs | every field at its own zero value |

Good Go code leans on this. A counter starts at `0` without saying so; a `bytes.Buffer` or
`sync.Mutex` is ready to use as declared. When you design your own types, try to make the zero
value mean something sensible (you'll see this again in the challenge).

### The built-in types

- **Integers**: `int8`, `int16`, `int32`, `int64` and the unsigned `uint8` ... `uint64`.
  `byte` is another name for `uint8`; `rune` is another name for `int32`. `int` and `uint`
  are 64 bits on every platform you'll deploy to, but they are still **different types** from
  `int64` and `uint64`: you can't add an `int` to an `int64` without converting one of them.
- **Floats**: `float64` (use this) and `float32` (about 7 significant digits; only for memory-
  tight arrays or a format that demands it). Floats are approximations in binary:
  `0.1 + 0.2 == 0.3` is false. Never use them for money; use integer cents or micros (the
  cloud billing APIs do exactly this).
- **`string`**: an immutable sequence of bytes, by convention UTF-8.
- **`bool`**: `true` or `false`. Nothing else converts to it; there is no "truthy". Write
  `if n != 0`, `if s != ""`.

Which integer type? Use `int` unless something outside your program fixes the size: a wire
protocol, a file format, a syscall, an API field (`uint16` for a port, `int64` for a Unix
timestamp, `uint64` for byte counts from `statfs`).

Integer literals can be written as `255`, `0xff`, `0o377` (octal) or `0b1111_1111`; the `_`
is a digit separator you can put anywhere between digits (`10_000_000`). File modes are octal:
write `0o600`, not `0600`, so readers don't mistake it for six hundred.

### Declaring variables

```go
var retries int            // zero value on purpose: "nothing yet"
var timeout = 30           // type from the value (int)
var port uint16 = 8443     // the literal's default type (int) isn't what you want
host := "api.example.com"  // inside functions: declare and assign, type inferred

var (                      // grouped declarations, common at package level
	defaultRegion = "us-east-1"
	maxBackoff    = 30
)
```

Rules of thumb:

- Inside a function, `:=` is the normal form.
- Use `var x T` when the zero value is the point. It tells the reader "this starts empty".
- Use `var x T = v` when the value's default type is wrong for you (`var b byte = 20`).
- `:=` is not allowed outside functions. At package level it's always `var`.
- Keep package-level variables effectively read-only. A mutable global makes every function
  that touches it harder to test and unsafe to call from two goroutines at once.

`:=` has a subtlety that causes real bugs: it only needs **one** new name on the left, and
it re-uses any name already declared *in the same block*. In an inner block it declares fresh
variables instead, shadowing the outer ones. l03 covers this in detail because it is the
classic way to lose an `err`.

### Unused variables and imports are errors

```
./main.go:7:2: declared and not used: count
./main.go:4:2: "os" imported and not used
```

Both are compile errors, not warnings. The check is shallow: one read anywhere is enough, so a
value you write and then overwrite before reading still compiles. Linters (`staticcheck`,
`ineffassign`) catch those. Unused **package-level** variables and unused constants are
allowed.

To deliberately ignore a value, assign it to the **blank identifier** `_`.

### Constants, typed and untyped

A `const` is a value the compiler knows: a literal, or an expression made only of literals,
other constants and a few built-ins (`len` of a constant string, for example). There is no way
to make a *runtime* value immutable: no `final` variable, no read-only slice or map.

Most constants are **untyped**:

```go
const pageSize = 4096        // untyped integer constant
var a int64 = pageSize       // fine
var b float64 = pageSize     // fine
var c uint16 = pageSize      // fine: 4096 fits
var d uint8 = pageSize       // compile error: 4096 overflows uint8
```

An untyped constant behaves like the literal it stands for: it takes on whatever compatible
type the context needs, and the compiler checks that it fits. When nothing decides, it gets a
**default type** (`int`, `float64`, `rune`, `string`). A **typed** constant
(`const pageSize int64 = 4096`) only goes where an `int64` goes.

Untyped constants are also computed with arbitrary precision at compile time, so
`const big = 1 << 100; const small = big >> 98` is legal and `small` is 4.

### `iota`: numbering constants

Inside a `const` block, `iota` is 0 on the first line and goes up by one on every line. A line
with no expression repeats the previous expression with the new `iota`:

```go
type Phase int

const (
	Pending Phase = iota // 0
	Running              // 1
	Succeeded            // 2
	Failed               // 3
)

const (
	_  = iota             // skip 0
	KB = 1 << (10 * iota) // 1 << 10
	MB                    // 1 << 20
	GB                    // 1 << 30
)
```

Two warnings:

- **The zero value of the type is the first constant.** A variable you forgot to set holds
  that value. Make it the harmless one (`Unknown`, `Pending`, `OK`), or burn it with `_`.
  If the first constant is `Critical`, every unset field is an emergency.
- Inserting a line in the middle renumbers everything after it. Use `iota` only for values
  that live inside your program. If the number is stored in a database, sent over the wire or
  defined by a spec, write it out explicitly.

Go has no real enums: nothing stops `Phase(42)`. `iota` just saves typing.

### Conversions: always explicit, sometimes lossy

Go never converts between numeric types for you. You write `T(v)`:

```go
var used, total uint64 = 30, 120
pct := float64(used) / float64(total) * 100 // 25
```

What a conversion does to the value:

| Conversion | Effect |
|---|---|
| integer to wider integer | value kept |
| integer to narrower integer (`int32(x)` from `uint64`) | **keeps the low bits; silently wraps** |
| signed to unsigned (`uint64(-1)`) | same bits reinterpreted: 18446744073709551615 |
| float to integer | **truncates toward zero** (`int(2.9)` is 2, `int(-2.9)` is -2) |
| integer to float | nearest float (exact for integers up to 2^53) |

The compiler only checks **constants**. `uint8(300)` with a literal is a compile error; the
same conversion from a variable compiles and gives 44.

Arithmetic wraps too. Adding 1 to the largest `int64` gives the most negative one, and
subtracting a larger `uint64` from a smaller one wraps to a huge positive number. There is no
overflow panic. When a result can go out of range, check before you compute:

```go
func remaining(limit, used uint64) uint64 {
	if used >= limit {
		return 0
	}
	return limit - used
}
```

And watch the **order** of integer operations. `used / total * 100` with integers is 0 for
every `used < total`, because the division happens first and truncates. Either convert to
float first, or multiply first (`used * 100 / total`, if it can't overflow).

Integer division by zero panics at run time (`panic: runtime error: integer divide by
zero`). Float division by zero doesn't: it gives `+Inf`, `-Inf` or `NaN`, which then flows
silently through every later calculation. Guard the denominator either way.

### Strings, bytes and runes

A `string` is a read-only sequence of **bytes**. Go source is UTF-8, and most text you'll
handle is UTF-8, where one character (a Unicode **code point**) takes 1 to 4 bytes. A `rune`
is one code point, as an `int32`.

```go
s := "/srv/données"
len(s)                    // 13: bytes, not characters ("é" is 2 bytes)
utf8.RuneCountInString(s) // 12: characters
s[9]                      // 0xc3: a byte, the first half of "é"
s[:10]                    // "/srv/donn\xc3": slicing cuts in bytes, can split a character
[]rune(s)                 // 12 runes; slice and convert back with string(r[:n])
```

- `'é'` (single quotes) is a rune; `"é"` (double quotes) is a string. They are not
  interchangeable.
- Backquotes make a **raw string**: no escapes, can span lines. Ideal for regexes, JSON and
  YAML fixtures: `` `{"name": "web", "replicas": 3}` ``.
- `string(65)` is `"A"`, the character with code 65, **not** `"65"`. `go vet` flags this
  (`conversion from int to string yields a string of one rune, not a string of digits`).
  Use `strconv.Itoa(n)` or `fmt.Sprint(n)` for digits.
- `[]byte(s)` and `string(b)` convert between strings and byte slices (copying). Most I/O
  works in `[]byte`.

`len`, indexing and slicing are fine for ASCII. For anything a human typed (names, paths,
labels, messages) count and cut in runes, or use the `strings` and `unicode/utf8` packages.

## Try it

You need Go 1.25 or newer.

```bash
mkdir -p /tmp/l01 && cd /tmp/l01 && go mod init example.com/l01
```

1. **Zero values.** Write a `main` that declares `var` of each type in the table above (use
   `[]int`, `map[string]int` and `*int` for the nil ones) and prints them with
   `fmt.Printf("%#v\n", x)`. Predict each line first.
2. **Integer order of operations.** Print `30 / 120 * 100`, then `30 * 100 / 120`, then
   `float64(30) / 120 * 100`. Explain the first result.
3. **Wrap-around.** With `var a, b uint64 = 5, 7`, print `a - b`. With
   `var n uint64 = 5_000_000_000`, print `int32(n)`. Then try `int32(5_000_000_000)` with the
   literal and read the compile error.
4. **Untyped vs typed.** `const k = 1000` then `var x uint8 = k`. Read the error. Change it to
   `const k = 200` and try `var f float64 = k`. Now `const t int = 200` and
   `var f float64 = t`. Why does only the last one fail?
5. **Strings.** For `s := "日本/ログ"` print `len(s)`, `utf8.RuneCountInString(s)`, `s[:2]`
   with `%q`, and `string([]rune(s)[:2])`.
6. **vet.** Add `fmt.Println(string(42))` and run `go vet .`.
7. **iota.** Declare a `Severity` with `Critical` first, then `var s Severity` and print
   whether `s == Critical`. Reorder and print again.

`rm -rf /tmp/l01` when done.

## Common mistakes

- **Integer division before multiplying** (`used / total * 100`): always 0 or 100. Convert to
  `float64` first.
- **Unsigned subtraction** (`total - used` where `used` can exceed `total`): wraps to a value
  near 2^64. Compare first.
- **Narrowing a variable** (`int32(bytes)`, `int(someUint64)` on 32-bit targets): compiles,
  silently wraps. The compiler only catches constant overflow
  (`constant 5000000000 overflows int32`, or
  `cannot use k (untyped int constant 300) as uint8 value in variable declaration (overflows)`).
- **`mismatched types int and int64`**: Go never converts implicitly. Convert one side.
- **`string(n)` for a number**: produces a one-rune string. Use `strconv.Itoa`.
- **Byte slicing human text**: `s[:n]` can cut a multi-byte character in half and produce
  invalid UTF-8 (shown as `\xc3` with `%q`, or `�` on a terminal).
- **`iota` with the dangerous value first**: the zero value of the type is now that value.
- **Floats for money or for equality checks**: compare with a tolerance
  (`math.Abs(a-b) < 1e-9`), store money as integers.
- **A leading `0` on a literal**: `0755` is octal 493. Write `0o755` to make it obvious.

## Check yourself

1. What is the zero value of a `string`, a `[]string`, and a struct with an `int` and a
   `map[string]int` field?
2. Why does `var f float64 = 10` compile but `n := 10; var f float64 = n` not?
3. `var used, total uint64 = 30, 20`. What is `total - used`, and how do you write it safely?
4. What does `int(-3.7)` give? And `uint8(n)` where `n` is an `int` holding 260?
5. `s := "naïve"`. What are `len(s)` and `utf8.RuneCountInString(s)`, and why do they differ?
6. You add a constant at the top of an `iota` block that is stored in a database as an
   integer. What breaks?

<details>
<summary>Answers</summary>

1. `""`; `nil` (a nil slice, length 0); a struct whose `int` is `0` and whose map is `nil`
   (reading it works, writing to it panics; see l02).
2. `10` is an untyped constant and can become a `float64`. `n` is a typed `int` variable, and
   Go never converts between types implicitly: write `float64(n)`.
3. It wraps to 2^64 - 10 = 18446744073709551606. Check `if used >= total { return 0 }`
   before subtracting.
4. `-3` (truncation toward zero). `4`: conversion to a narrower integer keeps the low 8 bits
   (260 - 256).
5. 6 and 5. `len` counts bytes, and "ï" takes two bytes in UTF-8.
6. Every existing constant after it shifts up by one, so every stored value now decodes as the
   wrong constant. Persisted or wire values must be written explicitly.

</details>

## Further reading

- *Learning Go* (Jon Bodner), 2nd ed.: ch. 2 (predeclared types and declarations), ch. 3
  (the strings, runes and bytes section), ch. 7 (the `iota` section).
- The Go spec: [Constants](https://go.dev/ref/spec#Constants),
  [Numeric types](https://go.dev/ref/spec#Numeric_types),
  [Conversions](https://go.dev/ref/spec#Conversions),
  [Iota](https://go.dev/ref/spec#Iota),
  [The zero value](https://go.dev/ref/spec#The_zero_value).
- Go blog: [Constants](https://go.dev/blog/constants),
  [Strings, bytes, runes and characters in Go](https://go.dev/blog/strings).
- [Effective Go: Constants](https://go.dev/doc/effective_go#constants);
  packages [`strconv`](https://pkg.go.dev/strconv),
  [`unicode/utf8`](https://pkg.go.dev/unicode/utf8), [`math`](https://pkg.go.dev/math)
  (the `MaxInt64`-style limits).
