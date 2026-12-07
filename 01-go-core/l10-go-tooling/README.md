# l10 Go tooling: build metadata, linters, vulnerability checks, reproducible builds

By the end you can stamp a binary with its version and commit and read that back at runtime,
include or exclude code with build tags, cross-compile static binaries, make two builds of the
same commit byte-identical, and put formatting, vet, lint and vulnerability checks into a
Makefile and CI pipeline that actually fail when they should.

## Why it matters on a platform team

A platform team ships binaries other people run: CLIs on laptops, controllers in clusters,
agents on nodes. When one misbehaves, you need to know exactly which source it came from, so
every binary must carry its version and commit. Security will ask whether a CVE in some
dependency affects you; `govulncheck` answers that in one command. And a CI gate that prints
problems but exits 0 is worse than none, because everyone believes it.

## Concepts

### `go run`, `go build`, `go install`

- `go run ./cmd/tool args` compiles to a temporary directory and runs it. For trying things.
- `go build -o bin/tool ./cmd/tool` writes a binary where you say. For releases and CI.
- `go install ./cmd/tool` builds and puts the binary in `$(go env GOPATH)/bin` (or `GOBIN`).
- `go install example.com/x/cmd/tool@v1.4.0` installs a **specific version** of someone
  else's tool, ignoring your current module. Always give a version (`@latest` at minimum);
  without one, `go install` uses the version from the current `go.mod`, or fails outside a
  module.

Since Go 1.24 a module can also record its development tools in `go.mod`:

```bash
go get -tool honnef.co/go/tools/cmd/staticcheck@latest   # adds a "tool" line to go.mod
go tool staticcheck ./...                                # runs that exact version
```

Everyone on the team, and CI, then runs the same linter version, pinned like any dependency.

### What the toolchain records in a binary

Every Go binary built in module mode carries **build info**: the main module and its version,
every dependency with its version and hash, and build settings (`GOOS`, `GOARCH`,
`CGO_ENABLED`, `-tags`, `-trimpath`) plus, when built inside a git checkout, the VCS state.
Read it from outside:

```bash
go version -m ./bin/tool
```

```
./bin/tool: go1.27.4
	path	example.com/tool/cmd/tool
	mod	example.com/tool	v1.2.3
	build	-trimpath=true
	build	CGO_ENABLED=0
	build	GOARCH=amd64
	build	GOOS=linux
	build	vcs=git
	build	vcs.revision=4f1c0a...
	build	vcs.time=2026-01-02T03:04:05Z
	build	vcs.modified=false
```

and from inside, with `runtime/debug.ReadBuildInfo()`, which returns the same data as a
struct: `bi.Main.Version`, `bi.Deps`, and `bi.Settings` (a slice of key/value pairs).

The VCS fields (`vcs.revision`, `vcs.time`, `vcs.modified`) are added when `go build` runs
inside a git (or other VCS) checkout. Since Go 1.24 the main module's version is also taken
from VCS: a clean checkout at tag `v1.2.3` reports `v1.2.3`, one with uncommitted changes
`v1.2.3+dirty`, an untagged commit a pseudo-version like `v0.0.0-20260102030405-4f1c0a...`.
Outside a checkout, or with `-buildvcs=false`, there is no VCS data and the version is
`(devel)`. That is common: container builds often copy the source without `.git`, or set
`-buildvcs=false` to avoid "dubious ownership" errors from git.

### `-ldflags -X`: set a string at link time

The linker can overwrite a package-level string variable:

```go
package main

var version = "dev" // replaced at link time
```

```bash
go build -ldflags "-X main.version=v1.4.0 -X main.commit=$(git rev-parse HEAD)" ./cmd/tool
```

The symbol is the **import path** of the package plus the variable name; for package `main`
that is just `main.version`, but for a library it's `example.com/tool/internal/build.Version`.
It only works on `string` variables (not constants, not computed values). A typo is **not**
an error: the linker silently sets nothing. Check the result with the binary itself.

`-X` and build info complement each other. `-X` works anywhere, including builds without
`.git`; build info needs no build flags at all. A good `version` command prefers what was
injected, falls back to build info, and finally to a plain default, so it never lies.

### Build tags

A **build constraint** at the top of a file decides whether the file is part of the build:

```go
//go:build linux && !arm

package sysinfo
```

It must come before the `package` line, be followed by a blank line, and have **no space**
after `//` (`// go:build` is just a comment, and the constraint silently doesn't apply).
Constraints can use `GOOS`, `GOARCH`, `cgo`, Go versions (`go1.25`), and any custom tag you
pass with `-tags`:

```bash
go build -tags debugtools ./cmd/tool
```

File names do the same for platforms: `probe_linux.go` and `probe_windows.go` are only
compiled for that OS. Uses on a platform team: OS-specific code, integration tests that need
real infrastructure (`//go:build integration`, see l12), and debug-only commands kept out of
release builds.

### Cross-compiling and `CGO_ENABLED=0`

Set `GOOS` and `GOARCH` and the same toolchain builds for another platform, no extra
installs needed, as long as no C code is involved:

```bash
CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 go build -o dist/tool-darwin-arm64 ./cmd/tool
go tool dist list | head            # every supported GOOS/GOARCH pair
```

With cgo enabled, cross-compiling needs a C cross-compiler, and even a native build links
against the system's C library, so the binary may fail in a minimal or distroless image.
`CGO_ENABLED=0` gives a static binary (see l13 for why platform tools want that).

### Reproducible builds

Same source, same toolchain, same flags should give the **same bytes**. That lets anyone check
that a released binary really came from a given commit, and lets caches and signatures work.
Go is reproducible by design, with a few things to pin:

- **Paths.** Without `-trimpath`, the absolute directory of the source (and of the module
  cache) ends up in the binary, in stack traces and debug info. Two checkouts in different
  directories give different binaries. `-trimpath` replaces them with module paths.
- **Anything time-based.** `-X main.date=$(date ...)` changes every build. Use the commit
  time (`git log -1 --format=...`), which is fixed for a commit.
- **The toolchain.** A different Go version gives a different binary. Pin it (the
  `toolchain` line in `go.mod`, a fixed CI image, `GOTOOLCHAIN=local`).
- **Build settings and VCS state.** `CGO_ENABLED`, `-tags`, and `vcs.modified` are all
  recorded. A build that leaves files git can see (an untracked `bin/` directory) makes the
  *next* build "modified". Keep build outputs in `.gitignore`.

Check it: build twice, compare `sha256sum`; if they differ, `diff <(go version -m a)
<(go version -m b)` usually shows why.

### `go generate` and `embed`

`go generate ./...` runs commands written in source comments:

```go
//go:generate go tool stringer -type=Phase
```

It never runs automatically during `go build`; you run it and commit the output. In CI, run it
and fail if `git diff --exit-code` shows the generated files changed: that catches someone
forgetting to regenerate.

`//go:embed` puts files into the binary at build time (templates, default configs, SQL
migrations), so a single binary has everything it needs:

```go
import _ "embed"

//go:embed defaults.yaml
var defaultConfig []byte
```

### Static analysis: vet, staticcheck, golangci-lint

- **`go vet`** ships with Go and checks for real bugs: wrong `Printf` verbs, unreachable code,
  copying locks, misused `errors.As`. `go test` runs a subset automatically. No false
  positives by design, so always gate on it.
- **staticcheck** goes further: unused code, deprecated APIs, ineffective assignments,
  simplifications. Few false positives.
- **golangci-lint** runs many linters (including staticcheck) with one config file
  (`.golangci.yml`) committed to the repo. Pin its version in CI; new versions add checks.

### Vulnerability checks: `govulncheck`

```bash
go install golang.org/x/vuln/cmd/govulncheck@latest
govulncheck ./...                 # source mode
govulncheck -mode binary ./bin/tool
```

It compares your dependencies (and the standard library version) against the Go
vulnerability database, and in source mode it reports only vulnerabilities in functions your
code **actually calls**. That makes the output short enough to act on, unlike scanners that
flag every module that appears in `go.sum`. The fix is usually `go get module@fixed-version`
or a newer Go toolchain. Binary mode reads the build info, so it works on binaries you didn't
build, but can't point at source lines.

### A Makefile as the single entry point

CI should run the same commands a developer runs. A small Makefile (or `justfile`, or
script) gives both one entry point:

```make
lint:
	@test -z "$$(gofmt -l .)" || { echo "run gofmt -w on:"; gofmt -l .; exit 1; }
	go vet ./...
```

The trap: `gofmt -l` prints the files that need formatting but **exits 0** either way. A gate
must turn output into a non-zero exit. The same goes for any tool that "reports": check what
its exit code means before trusting it in CI.

A typical pipeline, cheapest first: `gofmt` check, `go vet`, linter, `go test -race`,
`govulncheck`, build (reproducible, with version stamped), then publish.

## Try it

```bash
mkdir -p /tmp/tooltry && cd /tmp/tooltry && go mod init example.com/tooltry
cat > main.go <<'EOF'
package main

import (
	"fmt"
	"runtime/debug"
)

var version = "dev"

func main() {
	fmt.Println("version var:", version)
	if bi, ok := debug.ReadBuildInfo(); ok {
		fmt.Println("module version:", bi.Main.Version)
		for _, s := range bi.Settings {
			fmt.Printf("  %s=%s\n", s.Key, s.Value)
		}
	}
}
EOF
go run .
go build -o a . && go build -ldflags "-X main.version=v0.1.0" -o b . && ./b | head -2
go build -ldflags "-X main.verison=v0.1.0" -o c . && ./c | head -1      # note the typo
go version -m a
```

Then:

1. `git init -q && git add -A && git commit -qm one && git tag v0.1.0`, rebuild `a`, run
   it. Edit `main.go`, rebuild, run again. Compare the version lines and `vcs.modified`.
2. Reproducibility: `cp -R /tmp/tooltry /tmp/tooltry2`, build in both directories, compare
   `sha256sum`. Repeat with `-trimpath` in both.
3. Add a file `extra.go` with `//go:build extra` that prints something from an `init`
   function. Build with and without `-tags extra`. Then change the line to `// go:build extra`
   and see what happens.
4. `GOOS=windows GOARCH=arm64 CGO_ENABLED=0 go build -o t.exe . && go version -m t.exe | grep GO`.
5. `gofmt -l .; echo "exit $?"` after breaking a file's indentation.

`rm -rf /tmp/tooltry /tmp/tooltry2` when done.

## Common mistakes

- **Wrong `-X` path.** `-X version=...` or `-X main.Version=...` when the variable is
  `version`: no error, the default stays. Use the full import path for non-main packages.
- **`-X` on a constant** (`const version = "dev"`): silently ignored.
- **Build date from `date`**: every build differs. Use the commit time.
- **No `-trimpath`**: binaries differ by build directory, and stack traces leak paths like
  `/home/someone/src/...`.
- **`// go:build` with a space**: the file is always compiled.
- **A gate that never fails**: `gofmt -l .` exits 0; so does a script that pipes a linter
  into `tee` without `set -o pipefail`.
- **cgo in a release build**: `not found` or `exec format error` in a minimal container,
  or cross-compiles that need a C toolchain.
- **`go install tool` without `@version`** in CI: different machines get different versions.

## Check yourself

1. A binary built with `-buildvcs=false` and no `-ldflags` runs `debug.ReadBuildInfo()`.
   What is `bi.Main.Version`, and is there a `vcs.revision` setting?
2. Your `-X main.Commit=abc` build still prints `commit: unknown`. Name two possible causes.
3. Two CI runners build the same commit and get different SHA-256 hashes. List three things
   to check.
4. What does `govulncheck` do that a scanner reading `go.sum` doesn't?
5. How do you keep an integration test out of normal `go test ./...` runs with a build tag,
   and how do you run it?
6. Why does `make lint` need more than `gofmt -l .`?

<details>
<summary>Answers</summary>

1. `(devel)`, and there are no `vcs.*` settings: VCS stamping was turned off.
2. The variable is `commit` (lower case), not `Commit`; or it is a constant; or it lives in
   another package and needs the full import path; or the build that ran wasn't the one with
   the flag.
3. `-trimpath` (different checkout paths), anything time-based in `-ldflags`, the Go version,
   `CGO_ENABLED` and `-tags`, and `vcs.modified` (build outputs or generated files that git
   sees as changes). `go version -m` on both binaries shows most of these.
4. It checks whether your code actually calls the vulnerable functions (source mode), so it
   reports what affects you rather than every module that happens to be in the graph.
5. Put `//go:build integration` at the top of the test file. Normal runs skip it; run it with
   `go test -tags integration ./...`.
6. `gofmt -l` lists unformatted files but exits 0 regardless, so make never sees a failure.
   Turn non-empty output into a non-zero exit, and run `go vet` too.

</details>

## Further reading

- *Learning Go*, 2nd ed. (Jon Bodner): ch. 11 (Go tooling).
- [`go` command reference](https://pkg.go.dev/cmd/go): build flags, `go install`,
  [build constraints](https://pkg.go.dev/cmd/go#hdr-Build_constraints),
  [`go generate`](https://pkg.go.dev/cmd/go#hdr-Generate_Go_files_by_processing_source).
- [`runtime/debug.ReadBuildInfo`](https://pkg.go.dev/runtime/debug#ReadBuildInfo),
  [`cmd/link` flags](https://pkg.go.dev/cmd/link), [`embed`](https://pkg.go.dev/embed).
- Go blog: [Perfectly Reproducible, Verified Go Toolchains](https://go.dev/blog/rebuild),
  [Govulncheck v1.0.0 is released](https://go.dev/blog/govulncheck).
- [Go vulnerability management](https://go.dev/doc/security/vuln/),
  [Managing tool dependencies](https://go.dev/doc/modules/managing-dependencies#tools).
- [staticcheck](https://staticcheck.dev/docs/), [golangci-lint](https://golangci-lint.run/).
