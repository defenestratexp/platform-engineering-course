# l13 Reflection, `unsafe` and cgo: what they're for, and why ops tools avoid them

By the end you can read and write code that uses `reflect` to work with struct tags, explain
what reflection costs, recognise `unsafe` and cgo in a codebase and the risks they bring, and
explain why platform tools are built as static binaries with `CGO_ENABLED=0`.

## Why it matters on a platform team

You will rarely write reflection yourself, but you use it all day: `encoding/json`, YAML
libraries, `flag`-style config loaders and Kubernetes' API machinery all read struct tags by
reflection. When a field silently doesn't load, knowing how that works is the difference
between a five-minute fix and an afternoon. cgo matters even more: one dependency that turns
it on can make a binary fail in a distroless image, break cross-compiling in CI, and change
how DNS is resolved.

## Concepts

### Reflection: types and values at runtime

Normally the compiler knows every type. The `reflect` package lets code inspect a value whose
type it only learns at runtime, usually because it arrived as `any`:

```go
type Probe struct {
	Target  string        `check:"target" doc:"host:port to dial"`
	Timeout time.Duration `check:"timeout"`
	retries int
}

t := reflect.TypeOf(Probe{})
for i := range t.NumField() {
	f := t.Field(i)
	fmt.Println(f.Name, f.Type, f.Type.Kind(), f.IsExported(), f.Tag.Get("check"))
}
// Target string string true target
// Timeout time.Duration int64 true timeout
// retries int int false
```

Three ideas carry most of it:

- **`reflect.Type`** describes a type: its name, fields, methods, element type.
  **`reflect.Value`** holds a value of some type and lets you read or set it.
- **Kind vs type.** `Kind()` is the underlying category (`Int64`, `String`, `Struct`, `Slice`,
  `Pointer`...). `time.Duration` has kind `Int64`; if your code only switches on kind, it
  will parse `"30s"` as an integer and fail. Compare the type itself first:
  `f.Type == reflect.TypeFor[time.Duration]()`.
- **Settability.** `reflect.ValueOf(x)` holds a *copy*, so it can't be set. To change the
  caller's variable you need a pointer: `reflect.ValueOf(&x).Elem()`. Unexported fields are
  never settable from another package (`CanSet()` is false), which is exactly why
  `encoding/json` ignores them.

Calling a method that doesn't fit the kind panics: `NumField` on a pointer, `SetString` on an
int, `Elem` on a non-pointer, `IsNil` on a struct. Reflection code checks `Kind()` before
every step, and good packages turn those situations into errors instead of panics.

### Struct tags

A tag is the string literal after a field's type. By convention it is a list of
`key:"value"` pairs separated by spaces:

```go
Port int `json:"port,omitempty" env:"APP_PORT" default:"8080"`
```

`f.Tag.Get("env")` returns the value or `""`; `f.Tag.Lookup("default")` also tells you
whether the key was there at all, which matters when an empty string is a legitimate value.
Tags are just strings to the compiler: a typo like `json:port` (missing quotes) compiles, and
only `go vet` (the `structtag` check) notices.

### What reflection costs

- **Errors move to runtime.** The compiler can't check reflective code. A wrong kind is a
  panic in production, not a build error.
- **Speed.** Reflective field access and calls are much slower than direct code and
  allocate more. Fine for loading config once; noticeable in a hot loop handling every
  request.
- **Readability.** Readers can't follow what happens without running it.

So: use reflection where the code genuinely must handle *any* struct (encoders, decoders,
config loaders, test helpers that diff structs). If you know the types, write the code
directly, or use generics, which are checked at compile time.

### `unsafe`

Package `unsafe` steps outside Go's type safety: `unsafe.Pointer` converts between pointer
types, `unsafe.Sizeof`/`Offsetof` expose memory layout, `unsafe.String` and `unsafe.Slice`
build values over raw memory without copying. It exists for the runtime, `syscall`, and a few
performance-critical libraries.

The risks are the reason it's called that: code that depends on field layout, alignment or
endianness that the language doesn't promise; pointers kept as integers (`uintptr`) that the
garbage collector no longer knows about; reading another package's private fields, which
breaks silently on upgrade. Bugs show up as corrupted memory far from the cause, sometimes
only on one architecture. A platform tool has essentially no reason to import it, and a
review should ask hard questions when one does.

### cgo

`import "C"` (with C code in a comment above it) lets Go call C libraries. It's how Go reaches
things like SQLite, some crypto hardware libraries or system APIs without a Go equivalent.
The costs:

- **A C toolchain** is needed to build, in CI and on every developer machine.
- **Cross-compiling** needs a C cross-compiler for each target. `GOOS=darwin go build` no
  longer just works.
- **Dynamic linking.** A cgo binary normally links against the system's C library (glibc).
  Copied into `scratch`, `distroless/static` or Alpine (musl), it fails to start, often with
  the baffling `exec /app: no such file or directory` (the *loader* is missing, not the file).
- **Call overhead.** Each Go-to-C call costs far more than a Go function call, so cgo is a
  poor way to "speed things up".
- **Memory rules.** C must not keep Go pointers; breaking that rule compiles fine and fails
  unpredictably later.

### `CGO_ENABLED=0` and static binaries

With `CGO_ENABLED=0` the toolchain uses pure-Go implementations everywhere and produces a
**static** binary: no libc, nothing to install, runs on any Linux of that architecture,
including `FROM scratch`. Two standard-library packages behave differently:

- `net` uses Go's own DNS resolver instead of the system's (`getaddrinfo`). It reads
  `/etc/resolv.conf` and `/etc/hosts` itself. Usually fine; very unusual NSS setups (LDAP
  host lookups, some VPN clients) are only seen by the C resolver.
- `os/user` reads `/etc/passwd` directly instead of asking NSS.

Native builds enable cgo by default when a C compiler is present; cross-compiles disable it.
So the same `go build` can give a dynamic binary on a laptop and a static one in CI. Set
`CGO_ENABLED=0` explicitly in release builds, and check with `go version -m bin/tool | grep
CGO` or `file bin/tool` ("statically linked").

If a dependency requires cgo, the build fails with `CGO_ENABLED=0` (or the dependency
silently falls back to something slower): that is the moment to decide whether it is worth
it. For most platform tools (CLIs, controllers, exporters) it isn't: there is usually a
pure-Go alternative.

## Try it

```bash
mkdir -p /tmp/refltry && cd /tmp/refltry && go mod init example.com/refltry
cat > main.go <<'EOF'
package main

import (
	"fmt"
	"reflect"
	"time"
)

type Probe struct {
	Target  string        `check:"target"`
	Timeout time.Duration `check:"timeout"`
	retries int
}

func main() {
	p := Probe{Target: "db:5432", Timeout: 3 * time.Second}
	v := reflect.ValueOf(&p).Elem()
	for i := range v.NumField() {
		f := v.Type().Field(i)
		fmt.Printf("%-8s kind=%-7s settable=%-5v tag=%q\n", f.Name, f.Type.Kind(), v.Field(i).CanSet(), f.Tag.Get("check"))
	}
	v.FieldByName("Target").SetString("cache:6379")
	fmt.Println(p.Target)
}
EOF
go run .
```

Then:

1. Change `reflect.ValueOf(&p).Elem()` to `reflect.ValueOf(p)` and run. Read the panic.
2. Call `SetInt(1)` on the `retries` field. Read the panic.
3. Build twice and compare:
   `CGO_ENABLED=1 go build -o dyn . && CGO_ENABLED=0 go build -o static . && file dyn static`
   (a program this small may come out static either way, since it doesn't use `net` or
   `os/user`; import `"net"`, call `net.LookupHost("localhost")` in `main`, and try again).
4. `go version -m static | grep CGO`.

`rm -rf /tmp/refltry` when done.

## Common mistakes

- **Passing a value instead of a pointer** to a reflective setter: `reflect: reflect.Value.SetString
  using unaddressable value`.
- **Switching only on `Kind()`** and treating `time.Duration` as a plain integer.
- **Tags with typos**: `json:"name"` written as `json: "name"` or `json:name` compiles; run
  `go vet`.
- **Reflection in hot paths** where generics or plain code would do.
- **A cgo binary in a `scratch` or distroless image**: `exec ... no such file or directory`.
- **Assuming builds are static** because CI's were; a laptop build with cgo on isn't.

## Check yourself

1. What is the difference between a value's `Type` and its `Kind`? Give an example where it
   matters.
2. Why can't `encoding/json` fill an unexported field, in terms of `reflect`?
3. Name two costs of reflection compared with ordinary code.
4. A Go binary runs on your laptop but in a `FROM scratch` image prints
   `exec /app: no such file or directory`. What happened, and how do you fix it?
5. What changes about DNS resolution when you build with `CGO_ENABLED=0`?

<details>
<summary>Answers</summary>

1. `Type` is the exact type (`time.Duration`); `Kind` is its underlying category (`int64`).
   A config loader that only checks `Kind` parses durations as plain integers.
2. The field's `reflect.Value` is not settable (`CanSet` is false) from outside its package,
   so the decoder skips it.
3. Errors move from compile time to runtime panics; it is slower and allocates more; the code
   is harder to read and follow.
4. It was built with cgo, so it is dynamically linked and needs the C library's loader,
   which `scratch` doesn't have. Rebuild with `CGO_ENABLED=0` (or use an image with libc).
5. Go uses its pure-Go resolver, reading `/etc/resolv.conf` and `/etc/hosts` itself, instead
   of calling the system resolver through libc; NSS sources such as LDAP aren't consulted.

</details>

## Further reading

- *Learning Go*, 2nd ed. (Jon Bodner): ch. 16 (reflect, unsafe and cgo).
- Go blog: [The Laws of Reflection](https://go.dev/blog/laws-of-reflection).
- Package docs: [reflect](https://pkg.go.dev/reflect), [unsafe](https://pkg.go.dev/unsafe),
  [cgo](https://pkg.go.dev/cmd/cgo), [net: name resolution](https://pkg.go.dev/net#hdr-Name_Resolution).
- Go wiki: [cgo](https://go.dev/wiki/cgo).
