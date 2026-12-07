# l09 Modules and packages: versions, layout, workspaces, private code

By the end you can read and repair a `go.mod`, explain how Go picks dependency versions,
publish and consume a v2+ module, use `replace`, `exclude` and workspaces without breaking CI,
lay out packages so they don't form import cycles or leak internals, and fetch private modules
safely.

## Why it matters on a platform team

Platform teams own shared libraries (a retry package, a logging setup, a Kubernetes client
wrapper) that dozens of services import, and they own the CI that builds those services. Most
"Go is broken" tickets a platform engineer sees are really module problems: a `replace` that
points at someone's home directory, a v2 release nobody can import, a private repo that the
proxy can't reach, a `go.work` that makes a laptop build pass while CI fails. Knowing the
rules lets you fix these in minutes instead of guessing.

## Concepts

### Module, package, import path (a recap)

A **package** is one directory of `.go` files with the same `package` clause. A **module** is
a tree of packages versioned together, rooted at a `go.mod`. An **import path** is the module
path plus the directory inside the module. (f05 covers the basics; this lesson builds on it.)

The package *name* comes from the `package` line, not the directory, but keep them the same.
Names are short, lower case, one word, no underscores or hyphens: `retry`, `health`,
`kubeutil`. A directory with a hyphen (`deploy-tools`) can still hold `package deploytools`,
but every importer then has a name that doesn't match the path, which confuses readers.

### `go.mod` line by line

```
module example.com/platform/services/deployer   // this module's path

go 1.25                                         // minimum Go version for this module

require (
	example.com/platform/libs/retry/v2 v2.1.0   // minimum version needed
	golang.org/x/sync v0.10.0 // indirect        // needed only by a dependency
)

replace example.com/platform/libs/retry/v2 => ../../libs/retry
exclude golang.org/x/net v0.20.0
```

- `require` lists **minimum** versions. `// indirect` marks a module the build needs that no
  package in this module imports directly.
- `replace` swaps where a module's code comes from: another version, a fork, or a local
  directory (a path starting with `./` or `../`, relative to *this* `go.mod`). Replace only
  applies in the main module: if a library you depend on has a `replace`, it is ignored when
  you build.
- `exclude` forbids one specific version, for example one with a known bug.
- `go.sum` holds hashes of every module version downloaded (not of local-directory
  replacements). Commit it. A mismatch means the code changed under a version number, and
  the build stops: `verifying module: checksum mismatch`.

### Minimal version selection (MVS)

If your module needs `retry v2.1.0` and a dependency needs `retry v2.3.0`, Go uses **v2.3.0**:
the highest of the minimums anyone stated. It never picks "latest" on its own. Because the
answer depends only on `go.mod` files, the same source always gives the same build list,
without a separate lock file.

Consequences:

- Upgrading is explicit: `go get example.com/lib@v1.4.0`, or `go get -u ./...` (newer minor
  and patch), or `go get -u=patch ./...` (patches only).
- A security fix in a transitive dependency doesn't arrive by itself. Raise its minimum
  yourself with `go get`.
- `go mod graph` shows who requires what; `go mod why -m <module>` shows why a module is
  in the build at all.

### Semantic import versioning: v2 and beyond

Go module versions are semantic versions: `vMAJOR.MINOR.PATCH`. A new **major** version means
a breaking change. Go's rule: **a breaking change gets a new import path**. From v2 on, the
major version is the last element of the module path:

```
module example.com/platform/libs/retry/v2
```

and every import of it, inside and outside the module, uses that path:

```go
import "example.com/platform/libs/retry/v2"          // package name is still retry
import "example.com/platform/libs/retry/v2/backoff"
```

Why: v1 and v2 can then both be in one build (a service can migrate one package at a time),
and MVS never "upgrades" you across a breaking change. v0 and v1 have no suffix.

The usual mistakes when cutting v2: forgetting the `/v2` on the `module` line (then consumers
get `module declares its path as: ... but was required as: .../v2`), or forgetting to update
the module's *own* imports of its subpackages, which then silently point at the old v1 path.

### `internal/`

A package under a directory named `internal` can be imported only by code rooted at the
parent of `internal`. So `libs/health/internal/probe` is importable from `libs/health/...`
and nowhere else, even inside the same repository. The compiler enforces it:

```
use of internal package example.com/platform/libs/health/internal/probe not allowed
```

Put anything you don't want to support as API under `internal/`. Everything outside it that
is exported, people will import, and then you can't change it.

### Layout that avoids cycles

Go forbids import cycles (`import cycle not allowed`). If `config` imports `plan` and `plan`
imports `config`, one of them is doing the other's job. Fixes, in order of preference:

1. Move the shared thing down: a type or constant both need goes into the lower-level
   package, or a small new one that imports neither.
2. Have the higher-level package define an interface for what it needs, so it doesn't need
   the concrete type.
3. Merge the two packages if they were never really separate.

A simple shape for a service module:

```
cmd/deployer/main.go     flags, wiring, os.Exit: thin
config/                  settings, no business logic
plan/                    imports config
internal/...             anything not meant for others
```

There is no official layout standard; the "project-layout" repositories on GitHub are one
community's habit, not Go's rule. Keep it as flat as the code allows.

### `init()` and package-level state

Each package may have `func init()` functions; they run once, after the package's variables
are initialized and before `main` (or before tests). Importing the package is enough to run
them. That makes them a bad place for anything that can fail or depends on the environment:
reading env vars and panicking, opening connections, registering global handlers. Every
importer, including every test binary and every tool that only wanted one helper, pays for it
and can't opt out.

Prefer explicit setup: a `Load()` or `New()` the caller invokes, with an error to return. Keep
`init` for cheap, infallible work (filling a lookup table). A **blank import**
(`import _ "image/png"`) exists only to run a package's `init`; database drivers and image
decoders use it to register themselves.

### Workspaces: `go.work`

A workspace lets you develop several modules together without `replace` lines:

```bash
go work init ./libs/retry ./services/deployer   # writes go.work
go work use ./libs/health                       # adds a module
```

Inside the workspace, each `use`d module satisfies imports of its path directly, from disk.
That is convenient and dangerous: a module can import a sibling that its own `go.mod` never
requires, and it builds, but only inside the workspace. CI usually builds one module with
no workspace (`GOWORK=off`, or simply no `go.work` in the checkout), and fails. Two habits:

- Don't commit `go.work` for repos whose modules are consumed elsewhere; if you do commit one,
  have CI build every module with `GOWORK=off` too.
- `go env GOWORK` tells you whether a workspace is active and which file it is.

### Proxies, checksums and private modules

By default the `go` command downloads modules through `GOPROXY=https://proxy.golang.org,direct`
and checks every hash against the public checksum database (`GOSUMDB=sum.golang.org`). For
private code that's wrong twice: the public proxy can't fetch it, and asking it leaks the
repository name.

```bash
go env -w GOPRIVATE='github.com/acme-corp/*,git.example.com'
```

`GOPRIVATE` is a list of glob patterns. Matching modules skip the proxy and the checksum
database and are fetched directly from version control (git over https or ssh, with your
normal git credentials). Companies often run their own proxy (Athens, Artifactory, a cloud
artifact registry) and set `GOPROXY` to it; `GONOSUMDB` and `GONOPROXY` give finer control.
In CI, also consider:

- `GOFLAGS=-mod=readonly` (the default for `go build`) so CI never edits `go.mod`;
- `GOTOOLCHAIN=local` so a `go` line newer than the installed toolchain fails instead of
  downloading a toolchain from the internet;
- `go mod download` as a separate, cacheable step.

### Vendoring

`go mod vendor` copies all dependencies into `vendor/`; builds then use it automatically.
It's for air-gapped builds or audits. Re-run it after every dependency change or the build
fails with `inconsistent vendoring`.

## Try it

Make a v2 library and a consumer, with no network:

```bash
mkdir -p /tmp/modtry/{greet,app} && cd /tmp/modtry
cd greet && go mod init example.com/greet/v2 && cd ..
cat > greet/greet.go <<'EOF'
package greet

func Hello(name string) string { return "hello, " + name }
EOF
cd app && go mod init example.com/app
cat > main.go <<'EOF'
package main

import (
	"fmt"

	"example.com/greet/v2"
)

func main() { fmt.Println(greet.Hello("ops")) }
EOF
go mod edit -require=example.com/greet/v2@v2.0.0 -replace=example.com/greet/v2=../greet
go run .                 # hello, ops
cat go.mod
```

Then break it, one thing at a time, and read each error:

1. In `greet/go.mod`, remove `/v2` from the module line. `go run .` in `app/`.
2. Put it back. Change the replace target to `../greeter`.
3. Put it back. Delete the replace and the require lines; `GOPROXY=off go run .`.
4. Workspaces: `cd /tmp/modtry && go work init ./app ./greet`, then remove the require and
   replace from `app/go.mod` again. `cd app && go run .` works. `GOWORK=off go run .` doesn't.
5. `go mod graph` and `go list -m all` in `app/` (with the lines restored).

`rm -rf /tmp/modtry` when done.

## Common mistakes

- **A `replace` path relative to the wrong directory.** It's relative to the `go.mod` it is
  in: `replacement directory ../libs/retry does not exist`.
- **Missing `/v2`** on the module line or on internal imports: `module declares its path as:
  X but was required as: X/v2`, or a v1 path silently pulled in.
- **Works only in the workspace.** `no required module provides package ...` under
  `GOWORK=off`. Add the `require` (and `replace` for local code) to that module's `go.mod`.
- **Running `go get` to "fix" a wrong import path.** Fix the path instead.
- **Committing a `replace` to a path on your machine** (`=> /home/me/src/lib`).
- **Cycles from a "utils" or "types" package that grew.** Split by what the code is about.
- **Side effects in `init`.** A panic at import time shows up in every test and every tool.
- **Private module timeouts or 404s** from the proxy: set `GOPRIVATE`.

## Check yourself

1. Your module requires `lib v1.2.0`; one dependency requires `lib v1.5.0`, another
   `lib v1.3.0`. `v1.7.0` is the newest release. Which version is built, and why?
2. You release a breaking change to `example.com/kit`. What exactly changes in the repo, and
   what must consumers change?
3. Which directories may import `a/b/internal/c`?
4. Why does a `replace` in a library's `go.mod` have no effect on services that import it?
5. A build passes on a laptop and fails in CI with `no required module provides package`.
   Name two likely causes.
6. What does `GOPRIVATE` change about how a module is fetched?

<details>
<summary>Answers</summary>

1. `v1.5.0`: minimal version selection takes the highest of the stated minimums, never the
   newest release.
2. The module line becomes `example.com/kit/v2`, every internal import of its own packages
   gets `/v2`, and the release is tagged `v2.0.0`. Consumers change their imports and require
   to `example.com/kit/v2`; until they do, they keep getting v1.
3. Code in `a/b` and below it (`a/b/...`). Nothing else.
4. `replace` and `exclude` apply only in the main module, the one being built. A library's
   replaces are ignored when it is a dependency.
5. A `go.work` on the laptop satisfies an import the module's `go.mod` doesn't require; or a
   `replace` points at a directory that exists only on the laptop; or a missing `go mod tidy`.
6. Matching modules skip the module proxy and the public checksum database and are fetched
   directly from version control, using your git credentials.

</details>

## Further reading

- *Learning Go*, 2nd ed. (Jon Bodner): ch. 10 (modules, packages and imports).
- [Go Modules Reference](https://go.dev/ref/mod) (MVS, `go.mod` directives, `GOPRIVATE`).
- [Tutorial: Getting started with multi-module workspaces](https://go.dev/doc/tutorial/workspaces).
- Go blog: [Go Modules: v2 and Beyond](https://go.dev/blog/v2-go-modules),
  [Module Mirror and Checksum Database Launched](https://go.dev/blog/module-mirror-launch).
- [Organizing a Go module](https://go.dev/doc/modules/layout),
  [`go` command: internal directories](https://pkg.go.dev/cmd/go#hdr-Internal_Directories).
