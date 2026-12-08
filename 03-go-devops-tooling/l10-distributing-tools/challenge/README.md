# l10 challenge: a reproducible release for `opsinfo`

**Type:** build to a contract, with one bug to find. **Time:** 60-90 minutes.

`opsinfo` is a small CLI the team wants to hand out: to engineers on Linux and macOS laptops,
to CI runners on arm64, and to a Windows jump host. Today people build it themselves and
nobody can say which commit a given copy came from. A previous attempt at a release also
failed on macOS for reasons nobody wrote down. Write the release script, and make the tool
able to say exactly where it came from. No Docker needed.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go build -o opsinfo . && ./opsinfo version && ./opsinfo paths
```

`work/` is a module, `example.com/opsinfo`, with the CLI (`main.go`, `version.go`), per-OS
code for the data directory (`paths_unix.go`, `paths_windows.go`) and a stub `release.sh`.

## Contract

### `release.sh`

Run from `work/` as `VERSION=v1.2.3 ./release.sh` (`verify.sh` runs it with `bash`).

- `VERSION` is required. Without it (unset or empty), the script exits non-zero and builds
  nothing.
- It creates `dist/` holding **exactly** these five files, and nothing else:

  | File | Target |
  |---|---|
  | `opsinfo_linux_amd64` | Linux, x86-64 |
  | `opsinfo_linux_arm64` | Linux, ARM64 |
  | `opsinfo_darwin_arm64` | macOS, Apple silicon |
  | `opsinfo_windows_amd64.exe` | Windows, x86-64 |
  | `SHA256SUMS` | one line per binary in `sha256sum` format (`HASH  NAME`, names relative to `dist/`), so `cd dist && sha256sum -c SHA256SUMS` passes |

- Every binary is built with **cgo disabled** (statically linked), with **`-trimpath`**, and
  with `VERSION` set at **link time** so that it appears in the binary.
- Builds keep the default **VCS stamping**: every binary records the commit
  (`vcs.revision`) and must report **`vcs.modified=false`** when built from a clean commit.
- **Reproducible:** the same commit built in two different directories gives byte-identical
  binaries (and so an identical `SHA256SUMS`).
- If any build fails, the script exits non-zero.

### `opsinfo version`

Exactly five lines:

```
opsinfo v1.2.3
commit: 3f9a1c0e5b7d2a4c6e8f0a1b3c5d7e9f1a2b3c4d
modified: false
go: go1.27.4
platform: linux/amd64
```

- Line 1: the version set at link time; `dev` if none was set.
- `commit` and `modified`: the binary's own `vcs.revision` and `vcs.modified` build
  settings, or `unknown` when it was built outside version control.
- `go`: the Go version that built it. `platform`: the binary's `GOOS/GOARCH`.

### `opsinfo paths`

Unchanged from the starter: `data: DIR`, where on Unix-like systems (Linux **and macOS**)
`DIR` is `$XDG_DATA_HOME/opsinfo`, or `$HOME/.local/share/opsinfo` when `XDG_DATA_HOME` is
unset, and on Windows it is under `%LocalAppData%`.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS (under a minute; the first run compiles more)
```

`verify.sh` needs Linux, `git`, `file` and `sha256sum`; it exits `2` if one is missing. It
copies `work/` (without `dist/`) into **two fresh Git repositories at different paths**,
commits it in both with a fixed author and date (so both have the same commit hash), and
runs your script in each. Then it checks: `VERSION` is required; `dist/` has exactly the five
files and the checksums verify; the two runs are byte-identical; `go version -m` shows
`-trimpath=true`, `CGO_ENABLED=0`, the right `GOOS`/`GOARCH`, the commit and
`vcs.modified=false` for every binary, and each binary contains the version string; `file`
reports the right format and CPU for each; the Linux binary for your machine prints the right
`version` and `paths` output. Finally, a plain `go build` outside Git must print `dev` and
`unknown`.

## Rules

- No AI assistance. `go help build`, `go help buildconstraint`, `go doc runtime/debug.BuildInfo`,
  `go version -m`, `go tool dist list` and the tutorial are your references.
- Before changing any `.go` file, build for each of the four targets by hand and write down
  in `MY-NOTES.md` which one fails and the exact error.
- Standard library only. Don't edit `verify.sh` or `starter/`.
- Solutions are in a separate repository. Open one only after `verify.sh` passes, or after
  fifteen minutes stalled with your notes written.
