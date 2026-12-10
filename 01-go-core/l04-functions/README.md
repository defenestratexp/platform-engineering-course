# l04 Functions: multiple returns, closures, `defer`, call by value

By the end you can design a function's signature (including options and variadics), write
closures that hold their own state, predict exactly when a deferred call runs and what values
it sees, use a deferred closure with a named result to clean up after a failure, and say what
a callee can and can't change in the caller's data.

## Why it matters on a platform team

Every Go tool is built from small functions that return `(value, error)`, clean up after
themselves with `defer`, and pass behaviour around as function values: retry policies,
middleware, hooks, loggers. The failures are expensive and quiet: a job that walks ten thousand
files and dies with `too many open files`, a rollback that never runs because the deferred
check looked at the wrong `err`, a log line that always says `took 0s`.

## Concepts

### Signatures

```go
func resize(volume string, sizeGiB int, force bool) (int, error) { ... }
func split(addr string) (host, port string, err error) { ... }
```

Parameters are `name type`; adjacent parameters of the same type can share it
(`host, port string`). Results come after the parameters, in parentheses if there's more than
one. Every path through a function with results must end in `return` (or the compiler says
`missing return`).

Go has **no default arguments, no named arguments and no overloading**. Two idioms replace
them:

- **An options struct.** The caller sets only the fields it cares about; zero fields mean "use
  the default". Fill in the defaults in one place.

  ```go
  type DialOptions struct {
  	Timeout time.Duration // 0 means 5s
  	Retries int           // 0 means 3
  }
  func Dial(addr string, opts DialOptions) (*Conn, error)
  ```

- **Variadic parameters** for "zero or more of the same thing" (below).

If a function needs a dozen options, it probably does too much.

### Multiple results and errors

Go functions return as many values as they like. The convention is that `error` comes
**last**, and a non-nil error means the other results shouldn't be trusted:

```go
n, err := strconv.Atoi(s)
if err != nil {
	return 0, fmt.Errorf("parse replicas %q: %w", s, err)
}
```

The results are separate values, not a tuple: you must receive all of them (or discard some
with `_`). Calling a function as a plain statement discards all its results, which is fine for
`fmt.Println` and a bug for almost anything returning an `error`. (Errors in depth are l08.)

### Named results

```go
func split(addr string) (host, port string, err error) {
	host, port, err = net.SplitHostPort(addr)
	return host, port, err
}
```

Naming the results declares them as variables, initialised to their zero values. Two traps:

- A **bare `return`** (no values) returns whatever the named variables hold at that moment.
  In anything longer than a few lines, readers have to trace back to find out what that is.
  Write the values out.
- `return a, b` **assigns** `a` and `b` to the named results and then returns. So assigning to
  a named result earlier and then returning something else silently throws the earlier value
  away.

Named results are genuinely needed in one place: when a **deferred** function must read or
change the result. See below.

### Variadic parameters

```go
func Warnf(format string, args ...any) { ... }
func Hosts(primary string, others ...string) []string { ... }
```

The last parameter can be `...T`. Inside the function it's an ordinary `[]T` (nil if the
caller passed nothing). To pass an existing slice into a variadic parameter, **spread** it with
`...` at the call site:

```go
extra := []string{"b", "c"}
Hosts("a", extra...)
```

Without the dots, `Hosts("a", extra)` doesn't compile (`cannot use extra (variable of type
[]string) as string value`). But with `...any` it **does** compile: the whole slice becomes a
single argument. That's the classic wrapper bug:

```go
func Logf(format string, args ...any) {
	log.Printf("[sweep] "+format, args)    // BUG: passes one argument, a []any
	log.Printf("[sweep] "+format, args...) // right
}
```

The output gives it away: `[a b]` where you expected `a`, and `%!d(MISSING)` for the verbs that
got nothing.

### Functions are values

A function's **type** is its signature: `func(string) (int, error)`. Any function with that
signature can be stored in a variable, put in a map or a struct field, passed as an argument,
or returned. Calling a **nil** function value panics.

```go
type Check func(host string) error   // a named function type

checks := map[string]Check{
	"ping": pingHost,
	"disk": checkDisk,
}
for name, c := range checks { ... }
```

An **anonymous function** (function literal) is `func(...) ... { ... }` written inline.

### Closures

A function literal can use variables from the function around it. It doesn't copy them; it
**captures** the variables themselves, so it can read and change them, and they live as long as
the closure does:

```go
func counter() func() int {
	n := 0
	return func() int {
		n++
		return n
	}
}

a, b := counter(), counter()
a(); a()
fmt.Println(a(), b()) // 3 1: each call to counter made its own n
```

That last point is the reason to build stateful helpers this way. State that lives **inside**
the factory is per closure. State in a **package-level** variable is shared by every closure,
every goroutine, and every test in the package. A backoff whose attempt counter is a global
starts the second rollout already at its maximum delay.

Two more closure traps: `:=` inside the closure declares a new variable and shadows the
captured one (l03), and, before Go 1.22, closures created in a loop shared one loop variable
(also l03).

### `defer`

`defer f(args)` schedules a call to run when the **surrounding function returns**, by any path:
normal return, early return on error, or panic.

```go
f, err := os.Open(path)
if err != nil {
	return err
}
defer f.Close()
```

Three rules to know exactly:

1. **Arguments are evaluated when the `defer` statement runs**, not when the deferred call
   runs. `defer log.Printf("took %v", time.Since(start))` computes `time.Since(start)`
   immediately, which is roughly zero. To evaluate at exit time, defer a closure:

   ```go
   defer func() { log.Printf("took %v", time.Since(start)) }()
   ```

   (Note the `()` at the end: you defer a *call*.) `go vet` catches the `time.Since` case
   specifically: `call to time.Since is not deferred`.
2. **Deferred calls run last-in, first-out.** Defer `unlock`, then `close`, and `close` runs
   first. That's the order you want: undo in reverse order of setup.
3. **Deferred calls run when the function returns, not when a loop iteration or block ends.**
   A `defer f.Close()` inside a loop over ten thousand files keeps every file open until the
   whole function returns. The process hits its open-file limit (`ulimit -n`, often 1024) and
   `os.Open` starts failing with `too many open files`. Put the loop body in its own function
   and `defer` there.

`os.Exit` and `log.Fatal` end the process immediately and **skip** deferred calls.

### Named results + `defer`: acting on the outcome

A deferred closure runs after the `return` statement has set the results, and before the caller
receives them. If the results are **named**, the closure can read and even change them:

```go
func migrate(tx *Tx) (err error) {
	defer func() {
		if err != nil {
			tx.Rollback()
		}
	}()
	if err = tx.Exec(step1); err != nil {
		return err
	}
	return tx.Exec(step2) // assigns to err, then the deferred closure sees it
}
```

If `err` were a local variable instead of the named result, `return fmt.Errorf(...)` would set
the (unnamed) result but not the local, and the closure would see `nil`: the rollback would
never run. The same pattern is used to wrap every returned error with context, or to report the
error from `Close` on a file you wrote.

A related idiom: a constructor that returns its own cleanup, `(resource, cleanup func(), error)`.
Unused variables don't compile, so the caller is nudged into writing `defer cleanup()`.
`ctx, cancel := context.WithTimeout(...); defer cancel()` is the same shape.

### Go is call by value

Every argument is **copied** into the callee's parameter. What that means depends on what's in
the value:

| Caller passes | Callee changes it | Caller sees |
|---|---|---|
| `int`, `string`, `bool` | assigns a new value | nothing |
| a struct | sets a field | nothing (the struct was copied) |
| a map | adds or deletes keys | **the change** (the map value refers to the same table) |
| a slice | sets an element | **the change** (shared backing array) |
| a slice | `append`s | nothing: the caller's length is unchanged |
| a pointer | `*p = v` or `p.Field = v` | **the change** (l05) |

So a helper like `func setDefaults(o Options) { o.Retries = 3 }` does nothing useful: it
fills in a copy that's thrown away when it returns. Return the new value instead
(`o = withDefaults(o)`), or take a pointer (l05).

## Try it

```bash
mkdir -p /tmp/l04 && cd /tmp/l04 && go mod init example.com/l04
```

1. **Defer order and arguments.**

   ```go
   x := 1
   defer fmt.Println("first defer, x =", x)
   x = 2
   defer func() { fmt.Println("closure defer, x =", x) }()
   x = 3
   ```

   Predict the two lines and their order, then run it.
2. **Defer in a loop.** Create 2000 small files in a temp directory. Write a function that
   opens each and `defer`s `Close` in the loop. Run it under `ulimit -n 256` (in a subshell:
   `(ulimit -n 256; go run .)`). Read the error. Move the body to a helper and run again.
3. **Named results.** Write `func f() (err error)` with a deferred closure that wraps `err`
   with `fmt.Errorf("f: %w", err)` when it's non-nil, and return `errors.New("boom")`.
   Print the result. Then change `(err error)` to `error` with a local `var err error` and see
   what's lost.
4. **Closures.** Write the `counter` factory. Then move `n` to package level and run the same
   `a`/`b` lines.
5. **Variadic wrapper.** Write a `Logf` wrapper that forgets the `...` when forwarding `args`,
   call it with two arguments, and read the output.
6. **Call by value.** Pass a struct, a map and a slice (len 3, cap 10) to a function that
   changes a field, adds a key, sets element 0, and appends. Print all three afterwards.

`rm -rf /tmp/l04` when done.

## Common mistakes

- **`defer` in a loop**: resources pile up until the function returns.
  `too many open files`, or a lock held far longer than intended.
- **`defer fn(expensiveOrTimeDependentArg)`** when you meant "evaluate at exit": defer a closure.
- **Checking a local `err` in a deferred closure** instead of the named result: the closure
  never sees the error you returned.
- **Calling a nil function field** (`step.Undo()` when `Undo` is optional):
  `panic: runtime error: invalid memory address or nil pointer dereference`.
- **Forwarding `args` without `...`** to another variadic function.
- **Shared state in package variables** used by closures that should be independent.
- **Mutating a parameter copy** and expecting the caller to see it.
- **Ignoring the `error` result** by calling a function as a statement.

## Check yourself

1. Go has no default arguments. Name two ways to offer optional parameters.
2. `defer fmt.Println(time.Now())` at the top of a function that runs for 2 seconds: which time
   is printed?
3. A function defers three calls, A then B then C. In what order do they run? Do they run if
   the function panics? If it calls `os.Exit(1)`?
4. Why does a deferred rollback closure need the function's error to be a **named** result?
5. A function receives `s []int` with len 3 and cap 10, sets `s[0] = 9` and appends 4. What does
   the caller see?
6. Two closures come from two calls to the same factory. When do they share state, and when
   not?

<details>
<summary>Answers</summary>

1. An options struct whose zero fields mean "default", or a variadic parameter. (The
   "functional options" pattern, variadic functions that configure a struct, combines both.)
2. The time when the `defer` statement ran, at the start: arguments are evaluated immediately.
3. C, B, A (last in, first out). Yes on panic. No on `os.Exit`, which ends the process without
   running deferred calls.
4. Because `return expr` assigns `expr` to the function's result, not to some other local
   variable. Only a named result is a variable the deferred closure can see after the `return`
   has set it.
5. `s[0]` is 9 (shared backing array). The caller's slice still has length 3, so it doesn't see
   the 4, even though it was written into the shared array.
6. Variables declared inside the factory are created fresh on each call, so each closure has
   its own. Variables outside the factory (package level, or captured from an outer function)
   are shared by all of them.

</details>

## Further reading

- *Learning Go* (Jon Bodner), 2nd ed.: ch. 5 (functions).
- The Go spec: [Function types](https://go.dev/ref/spec#Function_types),
  [Function literals](https://go.dev/ref/spec#Function_literals),
  [Passing arguments to `...` parameters](https://go.dev/ref/spec#Passing_arguments_to_..._parameters),
  [Return statements](https://go.dev/ref/spec#Return_statements),
  [Defer statements](https://go.dev/ref/spec#Defer_statements).
- Go blog: [Defer, Panic, and Recover](https://go.dev/blog/defer-panic-and-recover).
- [Effective Go: Functions](https://go.dev/doc/effective_go#functions) (multiple returns,
  named results, defer).
- `go doc cmd/vet` and the
  [`defers` analyzer](https://pkg.go.dev/golang.org/x/tools/go/analysis/passes/defers).
