# f05 Go toolchain: modules, build, test, fmt, vet, `go doc`

By the end you can set up a Go module from nothing, explain how an import path finds its
code, build, test, vet and format a project the way every Go team expects, write table-driven
tests, read the documentation and compiler errors fluently, and cross-compile a binary for
another platform.

## Why it matters on a platform team

Most of the Kubernetes ecosystem is written in Go: Kubernetes itself, Helm, Terraform and its
providers, Prometheus, Argo CD, and the operators and CLIs a platform team writes for itself.
Reading those codebases, patching a provider, or shipping a small internal tool all start with
the toolchain. The `go` command is unusually opinionated: one formatter, one test runner, one
dependency system. Learn its model once and every Go repository looks familiar.

## Concepts

### The toolchain and its environment

Go ships as one directory (`GOROOT`) with the compiler, the standard library and the `go`
command. Everything else is configuration you can see with `go env`:

```bash
go version
go env GOROOT GOPATH GOMODCACHE GOCACHE GOOS GOARCH CGO_ENABLED GOTOOLCHAIN
```

- **`GOPATH`** (default `~/go`) is a leftover from before modules, when all Go code had to
  live under `$GOPATH/src`. Today it only matters as the parent of `GOMODCACHE`
  (`~/go/pkg/mod`, downloaded dependencies, read-only) and `~/go/bin` (where `go install`
  puts binaries; add it to your `PATH`). **Your code can live anywhere.**
- **`GOCACHE`** holds compiled packages and test results. It is why the second build is
  instant, and why `go test` sometimes prints `(cached)`.
- **`GOTOOLCHAIN`** controls automatic toolchain switching: if a module's `go.mod` asks for a
  newer Go than you have, the `go` command (1.21+) can download that version and re-run
  itself. `GOTOOLCHAIN=local` turns that off.

### Modules, packages and import paths

Three nested ideas:

- A **package** is one directory of `.go` files that all start with the same `package`
  line. It is the unit of compilation and of visibility.
- A **module** is a tree of packages released together, defined by a `go.mod` file at its
  root. The module has a **module path**, usually where it is hosted:
  `github.com/acme/tool`.
- A package's **import path** is the module path plus the directory:
  `github.com/acme/tool/internal/config`.

```
tool/
  go.mod               module github.com/acme/tool
  main.go              package main            -> the command
  internal/config/
    config.go          package config          -> import "github.com/acme/tool/internal/config"
```

`go.mod` records the module path, the minimum Go version (`go 1.25`), and the minimum version
of each dependency (`require` lines). `go.sum` records a cryptographic hash of every
dependency version, so a tampered or changed download is rejected. Commit both.

```bash
mkdir hello && cd hello
go mod init example.com/hello        # writes go.mod; the path doesn't need to exist online
go get github.com/google/uuid@latest  # add or upgrade a dependency (updates go.mod and go.sum)
go mod tidy                           # add what imports need, remove what they don't
```

When the code imports a package, the `go` command finds it in this order: the standard library,
then the main module's own directories, then the dependencies listed in `go.mod` (downloaded to
the module cache through the module proxy, `proxy.golang.org` by default). **Minimal version
selection**: if two dependencies need different versions of a third, Go picks the highest
*minimum* anyone asked for, never "latest". Builds are reproducible without a lock file.

### Visibility: upper case is exported

Go has no `public` or `private` keywords. An identifier (type, function, variable, constant,
struct field, method) is **exported**, visible to other packages, if its name starts with an
upper-case letter. Lower case means visible only inside its own package.

```go
package config

type Config struct {
    Region  string // exported field: other packages can read and set it
    retries int    // unexported: only code in package config can touch it
}

func Load(path string) (*Config, error) { ... } // exported
func parseLine(s string) (string, string)       { ... } // internal helper
```

This also explains a classic surprise: `encoding/json` lives in another package, so it can't
see unexported fields, and silently skips them.

A directory named **`internal`** adds a second boundary: packages under `a/b/internal/...` can
only be imported by code rooted at `a/b`. Use it for code you don't want other modules to
depend on.

`package main` with a `func main()` builds an executable. Any other package name builds a
library.

### The everyday commands

| Command | What it does |
|---|---|
| `go build ./...` | compile every package (`./...` means "this directory and all below"); for `main` packages in the current directory, writes a binary |
| `go run .` | build to a temporary location and run it; arguments after the package go to your program |
| `go test ./...` | build and run tests for every package |
| `go vet ./...` | static checks for likely bugs that compile fine: wrong `Printf` verbs, copied locks, unreachable code, bad struct tags |
| `gofmt -l .` / `gofmt -w .` | list / rewrite files that aren't in the one standard format (`go fmt ./...` runs `gofmt -w` on packages) |
| `go doc <pkg>` / `go doc <pkg>.<Name>` | documentation from source comments, in the terminal |
| `go install example.com/cmd/tool@v1.2.3` | build a command and put it in `~/go/bin` |
| `go mod tidy` | make `go.mod`/`go.sum` match the imports |
| `go list -m all` | the full, resolved dependency list |

CI on a Go repository almost always runs `gofmt -l` (must print nothing), `go vet`, and
`go test`. Formatting isn't a style debate in Go: there is exactly one format.

### Tests

Tests live next to the code in files ending `_test.go`, which normal builds ignore. A test is
a function `func TestXxx(t *testing.T)`. `t.Errorf` records a failure and carries on;
`t.Fatalf` records it and stops this test.

The Go idiom is the **table-driven test**: a slice of cases and one loop, with each case run as
a named **subtest** through `t.Run`:

```go
func TestCelsius(t *testing.T) {
    tests := []struct {
        name string
        f    float64
        want float64
    }{
        {"freezing", 32, 0},
        {"boiling", 212, 100},
        {"body", 98.6, 37},
    }
    for _, tt := range tests {
        t.Run(tt.name, func(t *testing.T) {
            if got := Celsius(tt.f); math.Abs(got-tt.want) > 0.01 {
                t.Errorf("Celsius(%v) = %v, want %v", tt.f, got, tt.want)
            }
        })
    }
}
```

Adding a case is one line, every failure names its case, and you can run one case alone:

```bash
go test -run 'TestCelsius/boiling' -v .
go test -count=1 ./...      # -count=1 bypasses the test result cache
go test -cover ./...        # statement coverage per package
go test -race ./...         # detector for data races (needs cgo)
```

Format failures as `Func(input) = got, want expected`. It reads naturally and tells the
reader everything without opening the test.

Two kinds of test package:

- `package config` in `config_test.go`: an **internal** test. It can use unexported names.
- `package config_test`: an **external** test. It must import the package and can only use
  exported names, exactly like a real caller. Good for testing the API you actually promise.

**Examples** are tests too. A function `func ExampleParse()` in a `_test.go` file, ending with
an `// Output:` comment, is compiled, run, and its printed output compared. It also appears in
`go doc` and on pkg.go.dev, so the documentation can't drift from the code.

### Reading documentation with `go doc`

```bash
go doc strings                 # package overview and exported names
go doc strings.Cut             # one function
go doc -all time               # everything, including all methods
go doc -src strconv.Atoi       # the source code
go doc net/http.Server.Shutdown
```

A doc comment is the comment immediately above a declaration, starting with the name:
`// Load reads the file at path and ...`. Write them for every exported name. `go doc` (and
`go vet` linters) read them.

### Reading compiler errors

Compiler errors are `file:line:column: message`, and the compiler stops after a few. Read
**the first one** first; later ones are often consequences. The common ones, with the exact
wording of current Go versions:

| Message | Meaning |
|---|---|
| `"os" imported and not used` | unused imports are errors, not warnings |
| `declared and not used: x` | so are unused local variables |
| `undefined: parseLine` | not declared, misspelled, or unexported in another package |
| `missing return` | a function with results can reach its end without `return` |
| `assignment mismatch: 1 variable but strconv.Atoi returns 2 values` | you ignored the `error` result: `n, err := ...` |
| `cannot use n (variable of type int) as string value in assignment` | Go never converts types implicitly; convert explicitly (`strconv.Itoa(n)`) |
| `x.retries undefined (cannot refer to unexported field retries)` | lower-case names belong to their package |

`go vet` messages look the same, for example
`fmt.Printf format %d has arg "hello" of wrong type string`. They compile; they are still
bugs.

### Cross-compiling

The Go compiler can target any supported platform from any other. Set `GOOS` and `GOARCH`:

```bash
GOOS=linux   GOARCH=arm64 go build -o dist/tool-linux-arm64 .
GOOS=darwin  GOARCH=arm64 go build -o dist/tool-darwin-arm64 .
GOOS=windows GOARCH=amd64 go build -o dist/tool-windows-amd64.exe .
go tool dist list            # every supported GOOS/GOARCH pair
```

This works out of the box as long as **cgo** (calling C code) isn't needed: when
cross-compiling, cgo is disabled by default and the pure-Go versions of `net` and `os/user`
are used. `CGO_ENABLED=0` also gives a **static binary** with no dependency on the system's C
library, which is what you want for `scratch` and distroless images (f04).

Two flags you'll see in release builds:

- `-trimpath`: strip local file system paths from the binary (reproducibility, privacy).
- `-ldflags "-s -w -X main.version=1.4.2"`: drop the symbol table and debug info (smaller),
  and set a string variable at link time, the usual way to stamp a version into a binary.

## Try it

You need Go 1.25 or newer (`go version`).

1. **A module from nothing.**

   ```bash
   mkdir -p /tmp/gotry/temps && cd /tmp/gotry
   go mod init example.com/gotry
   ```

   Write `temps/temps.go` (`package temps`) with an exported `Celsius(f float64) float64`
   and an unexported helper. Write `main.go` (`package main`) that imports
   `example.com/gotry/temps` and prints `temps.Celsius(212)`. `go run .`
2. **Visibility.** From `main.go`, call the unexported helper. Read the error.
3. **Tests.** Add `temps/temps_test.go` with the table-driven test above. `go test ./...`,
   then `go test -v -run 'TestCelsius/body' ./temps`. Break `Celsius` on purpose and read the
   failure output.
4. **An example.** Add `func ExampleCelsius()` that prints `temps.Celsius(212)` with
   `// Output: 100`, in a `package temps_test` file. Run `go test ./...` and `go doc ./temps`.
5. **Format and vet.** Mangle the indentation of a file, then `gofmt -l .` and `gofmt -d .`
   (shows the diff). Add `fmt.Printf("%d\n", "x")` and run `go vet ./...`.
6. **Compiler errors.** Add an unused import, an unused variable, and `n := strconv.Atoi("1")`.
   `go build .` and match each message to the table above.
7. **Cross-compile.** `GOOS=windows GOARCH=amd64 go build -o gotry.exe . && file gotry.exe`,
   and `CGO_ENABLED=0 go build -o gotry . && file gotry` (look for "statically linked").

`rm -rf /tmp/gotry` when done.

## Common mistakes

- **Working inside `$GOPATH/src` with old habits**, or setting `GO111MODULE`. Neither is
  needed with modules. Put the code anywhere, with a `go.mod`.
- **Module path doesn't match imports.** `go.mod` says `module example.com/tool` but code
  imports `github.com/me/tool/internal/x`. Go looks for that path as a *dependency*:
  `no required module provides package github.com/me/tool/internal/x; to add it: ...`.
  Running the suggested `go get` is the wrong fix; correct the import path.
- **Forgetting `go mod tidy`** after adding or removing imports: the same "no required module
  provides package" error for a new dependency, or CI failing on a `go.mod` that doesn't
  match the code.
- **Exporting by accident or not at all.** A lower-case struct field doesn't appear in JSON;
  an upper-case helper becomes part of your API forever.
- **Ignoring errors with `_`.** It compiles, and then you debug a nil pointer far from the cause.
- **Trusting `(cached)` test results** while debugging flaky or environment-dependent tests.
  Use `-count=1`.
- **`exec format error`** running a binary built for another `GOARCH`, or "no such file or
  directory" for a cgo binary in a minimal image (f04).

## Check yourself

1. What is the difference between a module and a package? What is an import path made of?
2. What are `GOPATH` and `GOMODCACHE` used for in a modules world?
3. Why can `encoding/json` not marshal a struct field called `password`?
4. What does `go test` do differently for `package span` and `package span_test` test files?
5. `go build` reports ten errors. Which do you read first, and why?
6. How do you build a Linux arm64 binary on an amd64 laptop, and when would that fail?

<details>
<summary>Answers</summary>

1. A package is one directory of Go files compiled together. A module is a versioned tree of
   packages with a `go.mod` at its root. An import path is the module path plus the
   package's directory inside the module.
2. `GOPATH` mostly just locates `GOMODCACHE` (downloaded dependency sources, read-only) and
   `~/go/bin` (installed commands). Your own code no longer has to live there.
3. It is unexported (lower case), so code in another package, including `encoding/json`,
   can't see it.
4. `package span` tests are compiled into the package and can use unexported names.
   `package span_test` tests are a separate package that imports `span` and can only use its
   exported API, like an outside caller.
5. The first. The compiler reports errors in order, and later ones are often caused by
   earlier ones (an undefined type makes every use of it an error).
6. `GOOS=linux GOARCH=arm64 go build`. It fails (or needs a C cross-compiler) when the code
   needs cgo, for example a dependency that wraps a C library.

</details>

## Further reading

- *Learning Go* (Jon Bodner), 2nd ed.: ch. 1 (setting up your Go environment), ch. 10
  (modules, packages and imports), ch. 11 (Go tooling), ch. 15 (writing tests).
- *Go for DevOps* (John Doak and David Justice): ch. 1-2 (Go language basics and
  essentials).
- Go documentation: [Tutorial: Create a Go module](https://go.dev/doc/tutorial/create-module),
  [How to Write Go Code](https://go.dev/doc/code),
  [Go Modules Reference](https://go.dev/ref/mod),
  [`go` command reference](https://pkg.go.dev/cmd/go),
  [Package testing](https://pkg.go.dev/testing),
  [Go Doc Comments](https://go.dev/doc/comment),
  [Go toolchains](https://go.dev/doc/toolchain).
- Go wiki: [TableDrivenTests](https://go.dev/wiki/TableDrivenTests).
