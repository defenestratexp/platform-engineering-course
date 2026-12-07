# l10 challenge: a binary that knows which build it is

**Type:** build to a contract. **Time:** 60-90 minutes.

During an incident the first question about any tool is "which version is running?", and
"v1.2" isn't a good enough answer when three builds were called v1.2. Your job: make `shipit`
report exactly which commit it was built from, and write the Makefile that builds it the same
way on every machine.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go run ./cmd/shipit version   # "not implemented"
```

`work/` is a module, `example.com/shipit`, with a stub command in `cmd/shipit/` and a stub
`Makefile`. Standard library only.

## Contract

### `shipit version`

```
$ shipit version
shipit v1.2.3 (commit 4f1c...e9, built 2026-01-02T03:04:05Z, go1.27.4 linux/amd64)
$ shipit version -json
{"version":"v1.2.3","commit":"4f1c...e9","date":"2026-01-02T03:04:05Z","go":"go1.27.4","platform":"linux/amd64","modified":false}
```

Exact text format: `shipit <version> (commit <commit>, built <date>, <go> <platform>)`.
The JSON object has exactly these six keys (any order); `modified` is a boolean.

Where the values come from, first match wins:

| Field | 1. `-ldflags -X` | 2. build info (`runtime/debug.ReadBuildInfo`) | 3. default |
|---|---|---|---|
| version | `main.version` | the main module's version, unless empty or `(devel)` | `dev` |
| commit | `main.commit` | the `vcs.revision` setting | `unknown` |
| date | `main.date` | the `vcs.time` setting | `unknown` |
| modified | - | the `vcs.modified` setting is `true` | `false` |

`go` is the Go version the binary was built with; `platform` is `GOOS/GOARCH` of the binary.
`main.version`, `main.commit` and `main.date` are string variables in package `main`, empty
unless set with `-X`.

### Commands and exit codes

- No command, or an unknown command: a usage message on stderr, exit 2.
- `shipit debug` exists **only** in binaries built with `-tags debugtools`. It prints every
  build setting from the build info, one `key=value` per line (for example `GOOS=linux`,
  `vcs.revision=...`, `-tags=debugtools`). In a normal build, `shipit debug` is an unknown
  command.

### `Makefile`

| Target | Must |
|---|---|
| `build` | write `bin/shipit` with `CGO_ENABLED=0` and `-trimpath`, setting `main.version` to `git describe --tags --always --dirty`, `main.commit` to the full commit hash, and `main.date` to the **commit** time in UTC, RFC 3339 with a `Z` (like `2026-01-02T03:04:05Z`), all via `-ldflags -X` |
| `lint` | exit non-zero if any file needs `gofmt`, or if `go vet ./...` reports anything |
| `test` | run `go test -race ./...` |
| `cross` | write `dist/shipit-linux-amd64`, `dist/shipit-linux-arm64`, `dist/shipit-darwin-arm64`, `dist/shipit-windows-amd64.exe`, same flags as `build` |
| `clean` | remove `bin/` and `dist/` |

`make build` must give correct values even when Go's own VCS stamping is turned off
(`GOFLAGS=-buildvcs=false`, common in container builds).

**Reproducible:** two `make build` runs of the same commit, one after the other or in two
checkouts in different directories, produce byte-for-byte identical `bin/shipit`.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS
```

`verify.sh` needs `git` and `make`. It works on temporary copies: it builds your command
plainly, with `-ldflags`, and inside a throwaway git repository tagged `v1.2.3`; runs every
Makefile target there (including a second clone in another directory); and checks that
`make lint` fails when it adds a badly formatted file or a `go vet` error.

## Rules

- No AI assistance. `go help build`, `go help buildconstraint`, `go doc runtime/debug`,
  `go version -m`, `git help describe` and the tutorial are your references.
- Before you write the Makefile, build by hand and inspect the result with `go version -m`.
  Note in `MY-NOTES.md` what changes in that output with `-trimpath`, `-tags`, and a dirty
  tree.
- Don't edit `verify.sh` or `starter/`.
