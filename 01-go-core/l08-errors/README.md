# l08 Errors: values, wrapping, `errors.Is`/`As`, and panics

By the end you can design the errors a package returns, add context at each layer without
losing the original cause, inspect an error chain with `errors.Is` and `errors.As` (including
joined errors), avoid the typed-nil trap, and decide when a `panic` is acceptable and how to
contain one.

## Why it matters on a platform team

Platform tools are glue: a deploy CLI calls a registry, which calls the network, which times
out. When that fails at 3 a.m., two things decide how bad the night is. Can the program tell a
*transient* failure (retry it) from a *permanent* one (fail fast) from one that needs a human
(page)? And does the message on the screen say which target, which image and which call
failed? Both come down to how errors are built and inspected, and Go makes you do it on
purpose.

## Concepts

### An error is just a value

`error` is a built-in interface with one method:

```go
type error interface {
	Error() string
}
```

Any type with an `Error() string` method is an error. Functions return it as the last result,
and the caller checks it right away:

```go
cfg, err := loadConfig(path)
if err != nil {
	return fmt.Errorf("load config %s: %w", path, err)
}
```

There are no exceptions and no hidden control flow. A failure is data that travels up the
call stack through ordinary `return` statements, so you can see every place it can go. The
price is repetition; the benefit is that every layer gets a chance to say *what it was doing*.

Two quick ways to make one:

```go
errors.New("queue is empty")                       // fixed text
fmt.Errorf("queue %q has %d stuck jobs", name, n)  // formatted text
```

### Sentinel errors

A **sentinel** is a package-level error variable that callers compare against. It means "this
specific, expected condition happened":

```go
package lease

var ErrHeld = errors.New("lease is held by another instance")
```

Callers check it with `errors.Is(err, lease.ErrHeld)`. A sentinel becomes part of your
package's public API the moment you export it: people will write code that depends on it, so
add one only for a condition callers need to react to.

### Custom error types

When the caller needs *data* about the failure (a status code, a key, a retry-after time), use
a struct type:

```go
type QuotaError struct {
	Resource string
	Limit    int
}

func (e *QuotaError) Error() string {
	return fmt.Sprintf("quota exceeded for %s (limit %d)", e.Resource, e.Limit)
}
```

Use a pointer receiver for `Error` and return `&QuotaError{...}`. Then the dynamic type in the
error interface is always `*QuotaError`, which is what `errors.As` callers will look for.

### Wrapping: add context, keep the cause

`fmt.Errorf` with the `%w` verb creates a new error whose message includes the old one *and*
which remembers the old one:

```go
if err := pull(ctx, ref); err != nil {
	return fmt.Errorf("pull %s: %w", ref, err)
}
```

The result has an `Unwrap() error` method that returns the inner error. A chain builds up as
the error climbs:

```
deploy web-eu: pull app:1.4.2: GET https://registry.example.com/...: 503 Service Unavailable
└─ wraps: pull app:1.4.2: GET ...: 503 ...
   └─ wraps: *HTTPError{StatusCode: 503}
```

Each layer adds the one fact it knows: which target, which image, which URL. That is the
message on-call reads. Compare with `%v`, which formats the inner error into the text but
**does not** keep it: the chain is cut, and nothing above can find the `*HTTPError` any more.

Use `%v` deliberately when you do *not* want callers to depend on an inner error (for example
it comes from a library you may swap out). Use `%w` when the cause is part of the contract.

Your own types can wrap too, by adding `Unwrap`:

```go
type JobError struct {
	Job string
	Err error
}

func (e *JobError) Error() string { return "job " + e.Job + ": " + e.Err.Error() }
func (e *JobError) Unwrap() error { return e.Err }
```

### `errors.Is` and `errors.As`

Once errors are wrapped, `err == lease.ErrHeld` and `err.(*QuotaError)` stop working: they
only look at the outermost value. The `errors` package walks the chain for you:

```go
if errors.Is(err, lease.ErrHeld) {      // is any error in the chain equal to ErrHeld?
	return nil                          // someone else is leader; that's fine
}

var qe *QuotaError
if errors.As(err, &qe) {                // is any error in the chain a *QuotaError?
	log.Printf("raise the %s quota above %d", qe.Resource, qe.Limit)
}
```

Mechanism: `errors.Is` compares each error in the chain with `==` (and calls an
`Is(error) bool` method if the type has one); `errors.As` checks whether each error can be
assigned to the type the target points at, and if so stores it there. Both stop at the first
match. `errors.As` must be given a **pointer** to a variable of an error type (or interface
type); anything else panics, and `go vet` warns you.

`errors.As` works with interfaces too, which is how you ask about *behaviour* instead of a
concrete type:

```go
var t interface{ Timeout() bool }
if errors.As(err, &t) && t.Timeout() {
	// net, net/http and context errors all answer this question
}
```

### Joined errors

Sometimes one call fails in several ways at once: a config with three bad fields, a rollout
where two of five targets failed. `errors.Join(errs...)` combines them (dropping any `nil`s,
and returning `nil` if nothing is left). A `fmt.Errorf` with more than one `%w` does the same.

These errors have `Unwrap() []error` (a slice) instead of `Unwrap() error`. `errors.Is` and
`errors.As` understand both forms and search the whole tree, depth first. But note: they
still stop at the **first** match. If a join holds a 503 and a 401, `errors.As(err, &httpErr)`
gives you whichever comes first. When you need "the worst of all of them", walk the tree
yourself:

```go
func walk(err error, visit func(error)) {
	for err != nil {
		visit(err)
		switch u := err.(type) {
		case interface{ Unwrap() []error }:
			for _, e := range u.Unwrap() {
				walk(e, visit)
			}
			return
		case interface{ Unwrap() error }:
			err = u.Unwrap()
		default:
			return
		}
	}
}
```

`errors.Unwrap(err)` only follows the single form; it returns `nil` for a joined error.

### The typed-nil trap

An interface value is `nil` only if it has *no type and no value*. A nil pointer of a concrete
type, stored in an interface, is not a nil interface:

```go
func check() error {
	var qe *QuotaError   // nil pointer
	if overLimit() {
		qe = &QuotaError{Resource: "cpu", Limit: 8}
	}
	return qe            // BUG: when not over the limit this returns a non-nil error
}
```

`check() != nil` is now always true, and calling `Error()` on it dereferences a nil pointer.
The same happens when you append a nil `*QuotaError` to a `[]error`. The rule: functions
return the `error` interface, and in the success path they `return nil` literally. Never keep
an error in a variable of a concrete pointer type and then return or store it as `error`.

### panic and recover

A **panic** stops normal execution of the goroutine, runs its deferred functions, and if
nothing stops it, crashes the whole program with a stack trace. The runtime panics on
programmer errors: nil map writes, out-of-range indexes, nil pointer dereferences.

`recover()`, called *inside a deferred function*, stops a panic in progress and returns the
value passed to `panic`:

```go
func safeRun(name string, fn func() error) (err error) {
	defer func() {
		if r := recover(); r != nil {
			err = fmt.Errorf("plugin %s panicked: %v", name, r)
		}
	}()
	return fn()
}
```

The named result `err` lets the deferred function change what the caller receives.

When is panic acceptable?

- For **programmer errors** that mean the program itself is wrong (an impossible `switch`
  case, a nil dependency at startup). Crashing loudly is better than continuing in a bad state.
- In `init` or `main` setup, like `regexp.MustCompile` on a constant pattern.

When is it not? For anything a caller could reasonably expect: bad input, a missing file, a
network failure. Those are errors.

`recover` belongs at **boundaries** where you run code you don't control and must keep going:
an HTTP server recovers panics per request (`net/http` does this for you), a job runner
recovers per job, a deploy tool recovers per plugin hook. A recover only protects its own
goroutine; a panic in a goroutine you started still kills the process.

### Messages that help on-call

A good error message, read in a log at 3 a.m., answers *what was being attempted, on what,
and what went wrong*, without opening the source:

- Lower case, no trailing punctuation, no "error:" or "failed to" chains: the caller adds its
  own prefix, so `fmt.Errorf("sync %s: %w", ns, err)` reads as a path:
  `sync payments: list pods: connection refused`.
- Include the identifiers a person would search for: target, namespace, image, URL, file.
- Don't include secrets: no tokens, passwords or full connection strings with credentials.
- Don't log *and* return the same error. Pick one; otherwise every failure shows up five times
  in the logs.

## Try it

Create a scratch module and make the trap visible:

```bash
mkdir -p /tmp/errtry && cd /tmp/errtry && go mod init example.com/errtry
```

`main.go`:

```go
package main

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
)

type ProbeError struct{ Host string }

func (e *ProbeError) Error() string { return "probe " + e.Host + " failed" }

func probe(host string) error {
	var pe *ProbeError
	if host == "" {
		pe = &ProbeError{Host: "?"}
	}
	return pe
}

func main() {
	_, err := os.Open("/does/not/exist")
	wrapped := fmt.Errorf("read inventory: %w", err)
	cut := fmt.Errorf("read inventory: %v", err)
	fmt.Println(wrapped)
	fmt.Println("wrapped Is ErrNotExist:", errors.Is(wrapped, fs.ErrNotExist))
	fmt.Println("cut     Is ErrNotExist:", errors.Is(cut, fs.ErrNotExist))

	var pathErr *fs.PathError
	if errors.As(wrapped, &pathErr) {
		fmt.Println("op:", pathErr.Op, "path:", pathErr.Path)
	}

	joined := errors.Join(wrapped, &ProbeError{Host: "db-1"})
	fmt.Println(joined)
	fmt.Println("probe(\"web\") == nil:", probe("web") == nil)
}
```

```bash
go run .
go vet .
```

Expect `true` for the wrapped error and `false` for the `%v` one, the `op` and `path` of the
`*fs.PathError`, a two-line joined message, and `probe("web") == nil: false`: the typed-nil
trap. Now:

1. Fix `probe` so the success path returns a nil `error`. Run again.
2. Change `errors.As(wrapped, &pathErr)` to `errors.As(wrapped, pathErr)` and run `go vet`.
   Read the warning.
3. Add a function that does `var m map[string]int; m["x"] = 1`, call it from a wrapper that
   recovers, and turn the panic into an error that names the function.

`rm -rf /tmp/errtry` when done.

## Common mistakes

- **`%v` where you meant `%w`.** The message looks right, but `errors.Is` and `errors.As`
  return false higher up. Nothing fails to compile; the retry logic just never fires.
- **Comparing with `==` or a type assertion after wrapping.** Works in a unit test that
  returns the sentinel directly, breaks the day someone adds context.
- **Returning a typed nil.** Symptom: `err != nil` on success, and printing it gives
  `%!v(PANIC=Error method: runtime error: invalid memory address or nil pointer dereference)`.
- **`errors.As` with a non-pointer target**: `panic: errors: target must be a non-nil
  pointer`, and `go vet` says `second argument to errors.As must be a non-nil pointer to
  either a type that implements error, or to any interface type`.
- **Matching on `err.Error()` text.** Breaks when anyone rewords a message. Use sentinels or
  types.
- **Assuming `errors.As` finds the worst of a joined error.** It finds the first.
- **Recovering everywhere.** A recover that hides a real bug turns a crash with a stack trace
  into silent wrong behaviour. Recover at a boundary, convert to an error, and report it.
- **Shadowed `err`.** `if x, err := f(); err != nil {...}` inside a block declares a new `err`;
  the outer one is still `nil` after it. Run `go vet` and, if your team uses it, staticcheck.

## Check yourself

1. What is the difference between `fmt.Errorf("x: %w", err)` and `fmt.Errorf("x: %v", err)`
   for a caller three layers up?
2. When would you export a sentinel error, and when a custom error type?
3. A function's signature is `func validate() *ValidationError` and the caller does
   `var err error = validate(); if err != nil {...}`. What goes wrong, and why?
4. An error is `errors.Join(a, b)` where both `a` and `b` wrap an `*HTTPError`. What does
   `errors.As` return, and how do you inspect both?
5. Your tool runs user-supplied plugin functions. Where do you put `recover`, and what do you
   do with the value?
6. Rewrite this message so it helps on-call: `Error: failed!! could not do request`.

<details>
<summary>Answers</summary>

1. `%w` keeps the original error in the chain, so `errors.Is`/`errors.As` can still find it.
   `%v` only copies its text; the caller can read the words but cannot test for the cause.
2. A sentinel for a condition with no extra data that callers branch on (`ErrNotFound`,
   `ErrHeld`). A custom type when the caller needs fields (status code, key, limit) or when you
   want to describe a behaviour such as `Timeout() bool`.
3. A nil `*ValidationError` assigned to an `error` interface makes a non-nil interface (it has
   a type). The check is always true. Return `error` and `return nil` in the success path.
4. The first `*HTTPError` in a depth-first walk (the one in `a`). To see both, walk the tree
   yourself, following `Unwrap() []error` into every branch.
5. In a deferred function at the boundary where the plugin is called, one per call. Turn the
   recovered value into an error that names the plugin (and the target or input), return it,
   and keep processing the rest.
6. Something like `deploy payments to eu-west: POST https://api.example.com/v1/releases: 503
   Service Unavailable`: what was attempted, on what, and the cause, lower case and without
   noise.

</details>

## Further reading

- *Learning Go*, 2nd ed. (Jon Bodner): ch. 9 (errors).
- Go blog: [Working with Errors in Go 1.13](https://go.dev/blog/go1.13-errors),
  [Error handling and Go](https://go.dev/blog/error-handling-and-go),
  [Defer, Panic, and Recover](https://go.dev/blog/defer-panic-and-recover).
- Package docs: [errors](https://pkg.go.dev/errors), [fmt.Errorf](https://pkg.go.dev/fmt#Errorf).
- Go FAQ: [Why is my nil error value not equal to nil?](https://go.dev/doc/faq#nil_error)
