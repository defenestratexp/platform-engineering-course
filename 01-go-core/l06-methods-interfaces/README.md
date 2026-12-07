# l06 Methods and interfaces

By the end you can declare your own types and methods, choose pointer or value receivers and
predict which interfaces each satisfies, use embedding without mistaking it for inheritance,
design small consumer-side interfaces, spot the "nil error that isn't nil" bug on sight, use
type assertions and type switches safely, and structure code so its dependencies can be faked
in tests.

## Why it matters on a platform team

Everything pluggable in Go is an interface: `io.Reader`, `http.Handler`, `error`, client-go's
`client.Client`, Terraform's `resource.Resource`. Writing tools that can be tested without a
real cloud account or cluster means putting the cloud calls behind small interfaces you own.
And two of the most common review comments on Go code are about this chapter: "this returns a
typed nil" and "this method needs a pointer receiver".

## Concepts

### Defined types

`type Name Underlying` creates a **new type** with the same representation as the underlying
one:

```go
type Percent float64
type HostSet map[string]struct{}
type CheckFunc func(host string) error
```

A defined type is distinct from its underlying type. You can't assign a `float64` variable to a
`Percent` without converting, and the new type has **none** of the methods of the type it was
defined from. It does keep the underlying type's operators (`+`, `<`, indexing a map) and
accepts untyped constants. Types like `Percent` or `Port` are cheap, executable documentation.

### Methods

A method is a function with a **receiver** between `func` and the name:

```go
type Volume struct {
	Mount       string
	Used, Total uint64
}

func (v Volume) Free() uint64 {
	if v.Used >= v.Total {
		return 0
	}
	return v.Total - v.Used
}

func (v *Volume) Grow(by uint64) {
	v.Total += by
}
```

- Methods are declared at package level, in the **same package** as the type. You can't add
  methods to `string` or to a type from another package (define your own type around it
  instead).
- No overloading: one method per name per type.
- Name the receiver with a short abbreviation of the type (`v`, `c`, `srv`), never `this` or
  `self`.

### Pointer or value receiver?

A **value receiver** (`func (v Volume)`) gets a **copy**. A **pointer receiver**
(`func (v *Volume)`) gets the address and can change the original. Use a pointer receiver
when:

- the method modifies the receiver;
- the type contains something that must not be copied, like a `sync.Mutex` (`go vet` reports
  `Inc passes lock by value: ... contains sync.Mutex`);
- the method must work on a nil receiver (below);
- the struct is large.

Convention: if **any** method needs a pointer receiver, make them **all** pointer receivers.

Go adds `&` and `*` for you when you call a method on a variable: `vol.Grow(10)` on an
addressable `Volume` variable becomes `(&vol).Grow(10)`. That's convenient, but it's only call
syntax. It hides the copy when a value-receiver method "modifies" its receiver: the change
happens to the copy and disappears.

### Method sets: which type has which methods

This is the rule that decides interface satisfaction:

| Type | Its method set contains |
|---|---|
| `T` | methods with **value** receivers |
| `*T` | methods with value **and** pointer receivers |

So if `Grow` has a pointer receiver, a `Volume` value does **not** have a `Grow` method as far
as interfaces are concerned; only `*Volume` does. The compiler says so precisely:

```
Volume does not implement Grower (method Grow has pointer receiver)
```

The automatic `&` from the previous section doesn't apply here. Put a pointer in the
interface: `var g Grower = &vol`.

### Nil receivers

A pointer-receiver method can be called on a nil pointer; Go just passes `nil` as the
receiver. That lets a method treat nil as a valid, empty value:

```go
func (c *Counter) Get(key string) int {
	if c == nil {
		return 0
	}
	...
}
```

A value-receiver method called through a nil pointer panics (Go has to copy `*p` to call it).
And as with any pointer parameter, the method can't make the caller's nil non-nil.

### Methods are functions too

`vol.Free` (no call) is a **method value**: a function bound to that particular `vol`, like a
closure. `Volume.Free` is a **method expression**: a plain function whose first parameter is
the receiver, `func(Volume) uint64`. Both come up when passing behaviour around.

Rule of thumb: logic that depends only on its inputs is a function; logic that depends on
configured state (a client, a base URL, a counter) is a method on the struct holding that
state.

### `iota` with defined types

`iota` (l01) and a defined type together are Go's nearest thing to an enum, and a `String()`
method makes the values print nicely:

```go
type Phase int

const (
	Pending Phase = iota
	Running
	Done
)

func (p Phase) String() string {
	switch p {
	case Pending:
		return "Pending"
	case Running:
		return "Running"
	case Done:
		return "Done"
	}
	return fmt.Sprintf("Phase(%d)", int(p))
}
```

`fmt` calls `String()` automatically because `Phase` now satisfies `fmt.Stringer`.

### Embedding is composition, not inheritance

A struct field with a type but no name is **embedded**. Its fields and methods are
**promoted**: you can use them as if they were the outer struct's own.

```go
type Logger struct{ Prefix string }

func (l Logger) Logf(format string, args ...any) { log.Printf(l.Prefix+format, args...) }

type Syncer struct {
	Logger            // embedded
	Interval time.Duration
}

s := Syncer{Logger: Logger{Prefix: "[sync] "}}
s.Logf("starting")   // promoted from Logger
```

What it is not:

- A `Syncer` is not a `Logger`. You can't pass a `Syncer` where a `Logger` is expected.
- There's no virtual dispatch. If `Logger` had a method that called `l.Logf`, it would call
  `Logger.Logf` even if `Syncer` defined its own `Logf`. The embedded value doesn't know it's
  embedded.
- If the outer type declares a field or method with the same name, the outer one wins; the inner
  one is still there as `s.Logger.Logf`.

Promoted methods do count toward the outer type's method set, so embedding is a quick way to
satisfy an interface, and embedding an **interface** in a struct is a common trick for test
fakes that implement only the one method a test needs.

### Interfaces

An interface type lists method signatures. Any type that has those methods **satisfies** it,
automatically. There's no `implements` keyword.

```go
type Sender interface {
	Send(a Alert) error
}
```

Because satisfaction is implicit, the **consumer** declares the interface it needs, not the
provider. Your dispatcher needs "something with `Send`"; it defines that one-method interface,
and a webhook client, a Slack client and a test fake all fit without knowing the interface
exists. Small interfaces (one or two methods, named with `-er`) are the Go norm: `io.Reader`,
`io.Writer`, `fmt.Stringer`. Bigger ones are built by embedding small ones
(`io.ReadCloser`).

**Accept interfaces, return structs.** Take dependencies as interfaces so callers can pass any
implementation, including fakes. Return concrete types so you can add fields and methods later
without breaking anyone. (Adding a method to an interface breaks every type that implemented
it.) The big exception is `error`, which is always returned as an interface.

A compile-time check that a type satisfies an interface, common in libraries:

```go
var _ Sender = (*WebhookSender)(nil)
```

### Adapting functions to interfaces

A function type can have methods. That lets a plain function satisfy a one-method interface,
the pattern behind `http.HandlerFunc`:

```go
type CheckerFunc func(host string) error

func (f CheckerFunc) Check(host string) error { return f(host) }
```

`CheckerFunc(myFunc)` is now a `Checker`. Note the **value** receiver: with `*CheckerFunc`,
only a pointer to a `CheckerFunc` variable would satisfy the interface, and
`CheckerFunc(myFunc)` would not.

### What an interface value is, and the typed-nil bug

An interface value is a pair: **(dynamic type, value)**. It is `nil` only when **both** are
unset.

```go
func validate(a Alert) error {
	var verr *ValidationError       // nil pointer of a concrete type
	if a.Host == "" {
		verr = &ValidationError{Field: "Host"}
	}
	return verr                     // BUG
}
```

When `verr` is nil, `return verr` puts `(type: *ValidationError, value: nil)` into the `error`
result. The type half is set, so `err != nil` is **true**. Callers reject every valid input, and
printing the error shows `<nil>`, which makes the log line look absurd: `rejected: <nil>`. The
fix: return a literal `nil` on success, and only convert a concrete pointer to an interface when
it is non-nil. The Go FAQ entry "Why is my nil error value not equal to nil?" is exactly this.

### Getting the concrete type back

`any` (an alias for `interface{}`) is the interface with no methods; every type satisfies it.
It says nothing about the value, so use it only for genuinely unknown data (decoded JSON of
unknown shape) or APIs like `fmt`.

To get a concrete value back out of an interface:

```go
s, ok := v.(string)    // type assertion, comma-ok form: ok false if v isn't a string
s := v.(string)        // one-value form: PANICS if v isn't a string

switch x := v.(type) { // type switch
case string:
	// x is a string
case int, int64:
	// x is still any here (more than one type in the case)
case nil:
	// v was a nil interface
default:
	// anything else: don't forget this case
}
```

Always use the comma-ok form unless a panic is genuinely the right response. The type must
match exactly: an assertion to `int` fails for a defined `type Count int`.

For errors, don't use assertions; use `errors.As` and `errors.Is`, which also look inside
wrapped errors (l08).

### Dependency injection without a framework

Put together, the pattern for testable code is:

1. Define small interfaces for what a component needs (`Sender`, `Clock`, `Store`).
2. Keep them in unexported fields of the component's struct.
3. Construct the component with a function that takes the interfaces:
   `NewDispatcher(s Sender) *Dispatcher`.
4. Wire the real implementations together once, in `main`. Tests wire in fakes.

No globals, no framework. Swapping the webhook for a queue, or for a fake that records what it
was sent, touches only `main` and the tests.

## Try it

```bash
mkdir -p /tmp/l06 && cd /tmp/l06 && go mod init example.com/l06
```

1. **Receivers.** Write `Counter` with `Inc()` on a value receiver and `Get()` on a value
   receiver. Increment three times and print. Switch `Inc` to a pointer receiver and repeat.
2. **Method sets.** Declare `type Incer interface{ Inc() }`. Try `var i Incer = c` and
   `var i Incer = &c` with the pointer-receiver `Inc`. Read the error for the first.
3. **vet.** Add a `sync.Mutex` field to `Counter`, make `Inc` a value receiver, and run
   `go vet .`.
4. **Typed nil.** Write the buggy `validate` above, call it on a valid alert, and print
   `err != nil`, `err`, and `fmt.Sprintf("%T", err)`.
5. **Embedding.** Give `Inner` methods `Hello()` and `Greet()` (which calls `Hello()`), embed it
   in `Outer`, and give `Outer` its own `Hello()`. Call `o.Greet()`. Which `Hello` ran?
6. **Type switch.** Write `describe(v any) string` with cases for `string`, `int`, `[]string`,
   `nil` and `default`, and call it with each.
7. **Function adapter.** Define `CheckerFunc` with a pointer receiver and try to assign
   `CheckerFunc(f)` to a `Checker`. Then switch to a value receiver.

`rm -rf /tmp/l06` when done.

## Common mistakes

- **Value receivers on types that are modified or hold a mutex**: changes vanish; vet reports
  copied locks.
- **Expecting `T` to satisfy an interface whose methods have pointer receivers**: only `*T`
  does.
- **Returning a nil concrete pointer as an `error`** (or any interface): non-nil interface.
- **One-value type assertions** on data you don't control: panics.
- **Type switches without `default`**: new types fall through silently.
- **Treating embedding as inheritance**: no substitution, no overriding of the inner type's
  calls.
- **Producer-side, kitchen-sink interfaces** returned from constructors: every new method is a
  breaking change, and nobody can fake the whole thing.
- **Concrete dependencies in constructors** (`NewDispatcher(*WebhookSender)`): untestable
  without the real thing.

## Check yourself

1. `Counter` has `Inc()` with a pointer receiver. Why does `c.Inc()` compile on a `Counter`
   variable, while `var i Incer = c` doesn't?
2. A function returns `error` and ends with `return verr`, where `verr` is a nil
   `*ValidationError`. What does the caller's `err != nil` give, and what does `fmt.Println(err)`
   print?
3. `Outer` embeds `Inner`. `Inner.Greet` calls `i.Hello()`. Both types define `Hello`. Which runs
   for `o.Greet()`?
4. What is "accept interfaces, return structs", and why return structs?
5. How does a plain function become an `http.Handler`?
6. When would you use a type switch, and why should it almost always have a `default`?

<details>
<summary>Answers</summary>

1. The call is rewritten to `(&c).Inc()` because `c` is addressable. That's call syntax only.
   For interfaces, method sets rule: `Counter`'s method set has no pointer-receiver methods, so
   only `*Counter` satisfies `Incer`.
2. `true`, because the interface holds the type `*ValidationError` (with a nil value). It prints
   `<nil>`. Return a literal `nil` when there's no error.
3. `Inner.Hello`. Embedding promotes methods but there's no dynamic dispatch: inside `Inner`'s
   method, `i` is an `Inner`.
4. Take small, consumer-defined interfaces as parameters so any implementation (including fakes)
   works; return concrete types so they can grow without breaking callers or implementers.
5. `http.HandlerFunc` is a function type with a `ServeHTTP` method that calls the function.
   Converting your function to `http.HandlerFunc` makes it satisfy `http.Handler`.
6. To handle a value whose concrete type is one of a known set (decoded JSON, optional
   interfaces). Without `default`, a new or unexpected type is silently ignored.

</details>

## Further reading

- *Learning Go* (Jon Bodner), 2nd ed.: ch. 7 (types, methods and interfaces).
- The Go spec: [Type declarations](https://go.dev/ref/spec#Type_declarations),
  [Method declarations](https://go.dev/ref/spec#Method_declarations),
  [Method sets](https://go.dev/ref/spec#Method_sets),
  [Struct types](https://go.dev/ref/spec#Struct_types) (embedded fields),
  [Interface types](https://go.dev/ref/spec#Interface_types),
  [Type assertions](https://go.dev/ref/spec#Type_assertions),
  [Type switches](https://go.dev/ref/spec#Type_switches).
- [Effective Go: Methods](https://go.dev/doc/effective_go#methods),
  [Interfaces and other types](https://go.dev/doc/effective_go#interfaces_and_types),
  [Embedding](https://go.dev/doc/effective_go#embedding).
- Go FAQ: [Why is my nil error value not equal to nil?](https://go.dev/doc/faq#nil_error),
  [Should I define methods on values or pointers?](https://go.dev/doc/faq#methods_on_values_or_pointers).
- Package [`net/http`](https://pkg.go.dev/net/http#HandlerFunc) (`HandlerFunc`).
