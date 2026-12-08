# l10 Distributing tools: versions, cross-compiling, build tags, reproducible releases

By the end you can stamp a version into a Go binary and read its build information back,
cross-compile for Linux, macOS and Windows on both amd64 and arm64, split per-OS code with
build constraints, produce byte-for-byte reproducible builds, publish checksums, explain where
SBOMs, signatures and tools like GoReleaser fit, and package a CLI in a minimal container
image.

## Why it matters on a platform team

A tool is only useful once people can get it: engineers on macOS laptops, CI runners on Linux,
the odd Windows jump host, Kubernetes Jobs on arm64 nodes. When something goes wrong, the
first question is "which build is this?", and `opsctl version` must answer it exactly: which
commit, built how. Supply-chain policies increasingly require that anyone can rebuild a
release and get the same bytes, and that each artifact has a checksum, an SBOM and a
signature. Go makes all of this cheap if you set it up deliberately.

## Concepts

### Before you ship: does the tool need a framework?

[l04](../l04-cli-tools/) compares the standard `flag` package with cobra in detail. For
distribution, the trade-off adds two points. **cobra** gives you shell completion for bash,
zsh, fish and PowerShell, and generated man pages and Markdown docs, almost for free: worth a
lot for a tool many people type daily. The **standard library** keeps the binary smaller and
leaves no third-party code to audit, patch and list in the SBOM: worth a lot for a tool
that mostly runs in CI. Neither choice changes anything else in this lesson.

### Version information: what you set and what Go records

**What you set, with the linker.** A package-level string variable can be overwritten at link
time:

```go
var version = "dev" // in package main
```

```bash
go build -ldflags "-X main.version=v1.4.2" -o opsctl .
```

`-X importpath.name=value` works only on a `string` variable (not a constant, not a
variable initialised by a function call) and uses the full import path for packages other
than `main` (`-X example.com/opsctl/internal/build.Version=v1.4.2`). A typo in the name is
silently ignored: the binary just says `dev`. Check the result, don't assume it.

**What Go records for you.** Every binary built in module mode carries build information:
the main module, every dependency with its version and checksum, and the build settings.
Read it from outside with `go version -m ./opsctl`, or from inside the program:

```go
info, ok := debug.ReadBuildInfo() // runtime/debug
if ok {
	fmt.Println(info.GoVersion, info.Main.Path, info.Main.Version)
	for _, s := range info.Settings {
		fmt.Println(s.Key, "=", s.Value) // -trimpath, CGO_ENABLED, GOOS, vcs.revision, ...
	}
}
```

When you build inside a Git checkout, `go build` adds the **VCS stamp** (the `-buildvcs`
flag, default `auto`): `vcs=git`, `vcs.revision` (the full commit hash), `vcs.time` (the
commit's time) and `vcs.modified` (`true` if `git status` shows anything: changes, or
**untracked files**, including your own build output if it isn't ignored). Since Go 1.24,
`go build` also sets `info.Main.Version` from VCS: the tag if the commit is tagged
(`v1.4.2`), otherwise a pseudo-version such as `v0.0.0-20260115120000-16fcde2d96e9`, with a
`+dirty` suffix when modified. A binary installed with `go install example.com/opsctl@v1.4.2`
gets `v1.4.2` there too. Outside a repository, the stamp is simply absent and
`Main.Version` is `(devel)`.

So which do you use? Usually both: `-X` for the version string your release process decides,
`ReadBuildInfo` for the commit and the dirty flag, which can't be faked by a flag and can't
be forgotten. A good `version` command prints all of it, and falls back sensibly
(`dev`, `unknown`) when built without either.

One detail: with `-trimpath`, `go version -m` does **not** list `-ldflags` (they can contain
paths). Check the version string by running the binary instead.

### Cross-compilation

The Go toolchain can build for any supported target from any host. Set two environment
variables:

```bash
GOOS=darwin GOARCH=arm64 go build -o dist/opsctl_darwin_arm64 .
GOOS=windows GOARCH=amd64 go build -o dist/opsctl_windows_amd64.exe .
go tool dist list            # every valid GOOS/GOARCH pair
```

No extra compilers are needed **as long as cgo is off**. cgo is how Go calls C code; when
it is on, building for another target needs a C cross-compiler and that target's C libraries.
When cross-compiling, Go turns cgo off by default, but for native Linux builds it is on when a
C compiler is present, and then the binary links dynamically against the system's C library
(`file` says `dynamically linked`). That binary may fail on a different distribution, and in
a `scratch` container it won't start at all (`exec ... no such file or directory`, which
means the dynamic loader is missing, not your binary). Set **`CGO_ENABLED=0`** explicitly for
release builds: pure Go, statically linked, the same everywhere. A few packages behave
differently without cgo (`net` and `os/user` use their pure-Go implementations); for most
tools that is what you want. A dependency that *needs* cgo, like some SQLite drivers, is the
usual reason a cross-build fails.

Two related knobs: `GOARM64`/`GOAMD64` choose a CPU feature level (`GOAMD64=v1`, the default,
runs on any x86-64), and `go build` adds `.exe` only if you let it pick the name. With `-o`
you name the Windows file yourself.

### Build constraints and per-OS files

Some code can't be shared between platforms: paths, signals, terminal handling, system calls.
Three ways to deal with it, from smallest to largest difference:

1. **`runtime.GOOS` in an `if` or `switch`.** Fine for small differences in data (a default
   path, a command name). Every branch is compiled on every platform, so every branch must
   compile everywhere.
2. **File name suffixes.** `paths_windows.go`, `term_linux.go`, `x_darwin_arm64.go`: the
   suffix is an implicit constraint and the file is compiled only for that target. Careful:
   the rule applies to any file whose name *ends* in a known GOOS or GOARCH, wanted or not.
3. **`//go:build` lines** for anything else: groups of systems, custom tags, combinations.

```go
//go:build unix && !darwin

package main
```

The expression uses `&&`, `||`, `!` and parentheses over GOOS names, GOARCH names, `unix`
(Go 1.19+: Linux, macOS, the BSDs and others), `cgo`, Go versions (`go1.25`) and any custom
tag you pass with `go build -tags=integration`. The line must come before the `package`
clause, may follow other comments, and must be followed by a blank line. You will still meet
the old `// +build` syntax (space for OR, comma for AND) in older code; it has been obsolete
since Go 1.17.

Every target you ship must end up with **exactly one** definition of each per-OS function:
none gives `undefined: defaultDataDir` for that target, two gives
`defaultDataDir redeclared in this block`. A native `go build` on your laptop proves nothing
about the other targets. Check each one:

```bash
GOOS=darwin GOARCH=arm64 go vet ./...                      # typechecks for that target
GOOS=windows go list -f '{{.GoFiles}}' .                    # which files that target compiles
```

### Reproducible builds

A build is **reproducible** when anyone building the same source with the same toolchain
gets the same bytes. Then a checksum identifies the source, a rebuild can verify a release
artifact, and a cache or a signature means something. Go is designed for this (its own
toolchain releases are reproducible), but a few things leak in if you let them:

- **Absolute paths.** By default the binary records the paths of source files (for stack
  traces and debug info), so a build in `/home/alice/src` differs from one in `/build`.
  **`-trimpath`** replaces them with module paths.
- **Build time.** `-X main.buildDate=$(date)` makes every build unique. If you want a date,
  use the commit's time (`git log -1 --format=%cI`), or read `vcs.time` from the build info.
- **Toolchain and settings.** Different Go versions produce different code, and so do
  different `CGO_ENABLED`, `GOAMD64`, `-tags` or `-ldflags`. Pin the toolchain (the
  `toolchain` line in `go.mod`, or a fixed CI image) and set everything explicitly in the
  release script rather than inheriting the environment.
- **Dirty trees.** An untracked file flips `vcs.modified` to `true`, which is recorded in
  the binary. Ignore your output directory in `.gitignore`.

The test is simple: build twice, in two different directories, and compare the hashes.

`-ldflags "-s -w"` strips the symbol table and DWARF debug information, which typically makes
binaries around a third smaller. It doesn't affect reproducibility. The cost: debuggers
and some profilers lose symbol names (stack traces from panics still work). Many teams strip
release binaries and keep an unstripped build for debugging.

### Checksums, SBOMs, signatures: the release around the binaries

- **Checksums.** A `SHA256SUMS` file in the `sha256sum` format (`HASH  filename`, two spaces)
  lets anyone run `sha256sum -c SHA256SUMS` after downloading. It detects corruption and
  tampering in transit, but not a compromised release page, which is why the checksum file
  itself gets signed.
- **SBOM** (software bill of materials): a machine-readable list of everything in the
  artifact. For a Go binary, `go version -m` is already a minimal one (every module and
  version). Tools such as Syft or cyclonedx-gomod write SPDX or CycloneDX files from it, and
  `govulncheck -mode=binary ./dist/opsctl_linux_amd64` checks the same embedded list against
  the Go vulnerability database.
- **Signatures and provenance.** Sigstore's `cosign` signs blobs and images, including
  "keyless" signing tied to a CI identity instead of a long-lived key. SLSA provenance is a
  signed statement of how and where an artifact was built. These are how a consumer checks
  that an artifact came from your pipeline, not just that it wasn't damaged.
- **GoReleaser** automates the whole release from one config file: the build matrix,
  archives per platform, checksums, SBOMs, signing, a GitHub or GitLab release, container
  images, Homebrew formulae and `.deb`/`.rpm` packages. It's the common choice once a tool
  has real users. Knowing what it does underneath (this lesson) is what lets you debug it.
- **From source.** For Go users, `go install example.com/opsctl@v1.4.2` builds and installs
  a tagged version, using the module proxy and checksum database to verify the source.

### Shell completion

Completion is a shell script that tells the shell what can follow the command name. The
common pattern is that the tool prints its own script: `opsctl completion bash`, which users
load with `source <(opsctl completion bash)` or install into the shell's completion
directory. cobra generates these for four shells, plus a hidden `__complete` command for
dynamic values (cluster names, service names). With the standard library you write the
script yourself; for a fixed set of subcommands bash needs one line,
`complete -W "version paths help" opsctl`.

### Container images for CLIs

A CLI often runs as a Kubernetes Job or a CI step, so it ships as an image too. A static
`CGO_ENABLED=0` binary needs almost nothing underneath it:

```dockerfile
# syntax=docker/dockerfile:1
FROM golang:1.27 AS build
WORKDIR /src
COPY go.mod ./
RUN go mod download
COPY . .
ARG TARGETOS TARGETARCH
RUN CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH \
    go build -trimpath -ldflags "-s -w" -o /out/opsctl .

FROM gcr.io/distroless/static-debian12:nonroot
COPY --from=build /out/opsctl /opsctl
ENTRYPOINT ["/opsctl"]
```

- **Match the builder to your `go.mod`.** Use an image whose Go version is at least the
  `go` line in `go.mod`; otherwise the build either fails or downloads a newer toolchain.
- **Multi-stage.** The first stage has the whole toolchain (hundreds of MB); the final image
  holds only the binary. Copying `go.mod` (and `go.sum`, once you have dependencies) and
  downloading modules before copying the source keeps the module download cached when only
  your code changes.
- **`distroless/static`** contains CA certificates, time zone data, `/etc/passwd` with a
  non-root user (`nonroot`, UID 65532) and nothing else: no shell, no package manager.
  **`scratch`** is completely empty: you must copy in CA certificates yourself (HTTPS calls
  fail with `x509: certificate signed by unknown authority` without them) and set a numeric
  `USER`. Fewer files means fewer scanner findings and less to exploit, at the price of no
  shell for `kubectl exec` debugging (use ephemeral debug containers instead).
- **Multi-arch.** `docker buildx build --platform linux/amd64,linux/arm64 .` sets
  `TARGETOS`/`TARGETARCH` for each platform. Because Go cross-compiles, add
  `--platform=$BUILDPLATFORM` to the first `FROM` so the compiler runs natively instead of
  under emulation, which is many times faster.
- **ko** builds Go images without a Dockerfile at all (static binary on a distroless base),
  if your team prefers that.

## Try it

A tiny tool, cross-compiled, inspected and rebuilt in a second directory.

```bash
mkdir -p /tmp/reltry && cd /tmp/reltry && git init -q && go mod init example.com/reltry
cat > main.go <<'EOF'
package main

import (
	"fmt"
	"runtime"
	"runtime/debug"
)

var version = "dev"

func main() {
	fmt.Printf("reltry %s on %s/%s, %s\n", version, runtime.GOOS, runtime.GOARCH, configDir())
	if info, ok := debug.ReadBuildInfo(); ok {
		fmt.Println("main module version:", info.Main.Version)
		for _, s := range info.Settings {
			if s.Key == "vcs.revision" || s.Key == "vcs.modified" {
				fmt.Println(s.Key, "=", s.Value)
			}
		}
	}
}
EOF
cat > dir_unix.go <<'EOF'
//go:build unix

package main

func configDir() string { return "~/.config/reltry" }
EOF
cat > dir_windows.go <<'EOF'
package main

func configDir() string { return `%AppData%\reltry` }
EOF
go build -o reltry . && ./reltry
```

There are no commits yet, so you get `main module version: (devel)`, no revision, and
`vcs.modified = true` (every file is uncommitted). Commit and build again:

```bash
printf 'dist/\nreltry\n' > .gitignore
git add -A && git -c user.name=me -c user.email=me@example.com commit -qm first
go build -o reltry . && ./reltry
touch scratch.txt && go build -o reltry . && ./reltry && rm scratch.txt
```

The first build prints a pseudo-version, the commit hash and `vcs.modified = false`. The second
shows `vcs.modified = true` and a `+dirty` version: an untracked file is enough.

Now a release matrix:

```bash
for t in linux/amd64 linux/arm64 darwin/arm64 windows/amd64; do
  GOOS=${t%/*} GOARCH=${t#*/} CGO_ENABLED=0 \
    go build -trimpath -ldflags "-X main.version=v0.1.0" -o "dist/reltry_${t%/*}_${t#*/}" .
done
file dist/*
go version -m dist/reltry_darwin_arm64 | grep -E 'GOOS|GOARCH|trimpath|CGO|vcs'
GOOS=windows go list -f '{{.GoFiles}}' .
(cd dist && sha256sum reltry_* > SHA256SUMS && sha256sum -c SHA256SUMS)
```

Expect `file` to show ELF x86-64 and aarch64 (both `statically linked`), Mach-O arm64 and a
PE32+ executable; the Windows file list to contain `dir_windows.go` and not `dir_unix.go`; and
four `OK` lines. Then prove reproducibility, and break it:

```bash
rm -rf /tmp/reltry2 && git clone -q /tmp/reltry /tmp/reltry2
for d in /tmp/reltry /tmp/reltry2; do
  (cd $d && CGO_ENABLED=0 go build -trimpath -o /tmp/r-$(basename $d) .)
done
sha256sum /tmp/r-reltry /tmp/r-reltry2      # identical
for d in /tmp/reltry /tmp/reltry2; do
  (cd $d && CGO_ENABLED=0 go build -o /tmp/r-$(basename $d) .)
done
sha256sum /tmp/r-reltry /tmp/r-reltry2      # different: the absolute paths are inside
```

If you have Docker, put the Dockerfile from the Concepts section in `/tmp/reltry` (change
`opsctl` to `reltry`), then run `docker build -t reltry .` and `docker run --rm reltry`. The
output says `linux`, whatever your host is, and the version ends in `+dirty`: the
uncommitted Dockerfile and the `.git` directory were both copied into the build context. `docker images reltry` shows the size: a few MB
on top of the distroless base.

Clean up with `rm -rf /tmp/reltry /tmp/reltry2 /tmp/r-reltry /tmp/r-reltry2` (and
`docker rmi reltry`).

## Common mistakes

- **`-X` with the wrong name** (`-X version=...`, `-X main.Version=...` for a lowercase
  variable, or the package name instead of its import path). No error; the binary says `dev`.
- **Forgetting `CGO_ENABLED=0`** for native Linux builds: a dynamically linked binary that
  works on the build machine and fails in `scratch` or Alpine with
  `exec /opsctl: no such file or directory`.
- **Testing only the host build.** The macOS or Windows build fails with
  `undefined: ...` because a constraint left that target with no implementation, and nobody
  notices until release day. Build or vet every target in CI.
- **A file name that is accidentally a constraint** (`config_linux.go` meant for everyone, or
  `helpers_test.go` that isn't a test). Or a misspelt suffix (`_darwn.go`) that is built
  everywhere.
- **Timestamps or paths in the binary**: `$(date)` in `-ldflags`, no `-trimpath`. Every
  build differs, and checksums mean nothing.
- **`vcs.modified=true` on release builds** from untracked build output or generated files
  in the working tree. Ignore them or build from a clean checkout.
- **`-buildvcs=false` to silence an error** (`error obtaining VCS status`, common in
  containers where `.git` is missing or owned by another user). It works, but the binary no
  longer knows its commit. Fix the checkout (or mark the directory safe for Git) instead.
- **A `scratch` image without CA certificates**: every HTTPS call fails with
  `x509: certificate signed by unknown authority`.

## Check yourself

1. Your release binary prints `version dev`. What are the likely causes?
2. What does `vcs.modified=true` mean in `go version -m` output, and how can a release
   pipeline produce it even with no code changes?
3. Why does `GOOS=linux go build` on a Linux laptop not guarantee a binary that runs in a
   `scratch` container, and what fixes it?
4. You add `//go:build linux` to `paths_unix.go`. Which targets break, with what error, and
   what constraint did you probably mean?
5. Two engineers build the same commit with the same Go version and get different SHA-256
   sums. Name two causes.
6. What does a `SHA256SUMS` file protect against, and what doesn't it protect against on its
   own?

<details>
<summary>Answers</summary>

1. The release build didn't pass `-X`, or passed it with the wrong symbol name (case,
   package path), which the linker ignores silently; or the variable isn't a plain string
   variable (a constant, or set by a function call).
2. The working tree had changes or untracked files when it was built. Build output written
   inside the repository (a `dist/` or the binary itself) without a `.gitignore` entry is
   enough, as are files generated earlier in the pipeline.
3. With a C compiler present, a native Linux build uses cgo and links dynamically against
   libc, which `scratch` doesn't have. `CGO_ENABLED=0` builds a static binary.
4. macOS (and every other non-Linux Unix) now has no definition of the function:
   `undefined: defaultDataDir`. Windows still builds from its own file. The intent was
   `//go:build unix` (or `linux || darwin`).
5. Absolute paths in the binary (no `-trimpath`, different checkout directories), a build
   timestamp in `-ldflags`, different settings (`CGO_ENABLED`, `GOAMD64`, `-tags`), or a dirty
   working tree on one side changing `vcs.modified`.
6. It detects a corrupted or altered download, as long as the checksum file itself is
   trustworthy. If an attacker can change the release page, they can change both, so the
   checksum file (or the artifacts) must also be signed.

</details>

## Further reading

- *Powerful Command-Line Applications in Go* (Ricardo Gerardi): ch. 11, "Distributing Your
  Tool" (per-OS files, build tags, cross-compilation, cgo, container images), and ch. 7,
  "Using the Cobra CLI Framework" (generated completion and docs).
- Go docs: [cmd/go](https://pkg.go.dev/cmd/go) (sections "Build constraints" and "Compile
  packages and dependencies" for `-trimpath`, `-buildvcs`, `-ldflags`),
  [runtime/debug](https://pkg.go.dev/runtime/debug) (`ReadBuildInfo`, `BuildInfo`),
  [Go Modules Reference](https://go.dev/ref/mod) (`go install pkg@version`),
  [Installing Go from source](https://go.dev/doc/install/source) (the list of valid
  `GOOS`/`GOARCH` pairs).
- Go blog: [Perfectly Reproducible, Verified Go Toolchains](https://go.dev/blog/rebuild),
  [Vulnerability management for Go](https://go.dev/blog/govulncheck).
- [GoReleaser](https://goreleaser.com/), [distroless images](https://github.com/GoogleContainerTools/distroless),
  [ko](https://ko.build/), [Syft](https://github.com/anchore/syft),
  [Sigstore](https://docs.sigstore.dev/), [SLSA](https://slsa.dev/).
