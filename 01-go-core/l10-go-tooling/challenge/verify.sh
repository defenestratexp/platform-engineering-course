#!/usr/bin/env bash
# Grades shipit in work/. Everything runs on temporary copies, so your files are never changed.
#   1. gofmt, go vet, go test -race
#   2. a plain build (no VCS, no -ldflags): version, commit and date fall back to defaults
#   3. a build with -ldflags -X: the injected values are reported
#   4. a build inside a tagged git repository: values come from debug.ReadBuildInfo
#   5. make build: -trimpath, CGO_ENABLED=0, values injected with -ldflags -X (checked with
#      VCS stamping off), reproducible across rebuilds
#      and across two checkouts in different directories
#   6. make cross: four platforms, each static and trimmed
#   7. the debugtools build tag adds `shipit debug`; without it the command does not exist
#   8. make lint passes on your code and FAILS on badly formatted code and on vet errors
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt
require_cmd git
require_cmd make

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
[ -f "$W/Makefile" ] || fail "work/ has no Makefile."
export GOTOOLCHAIN=local GOFLAGS=
unset GOOS GOARCH CGO_ENABLED

T=$(mktemp -d); trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
show() { sed 's/^/    /' "$1" | head -n 25 >&2; }
copy_src() { mkdir -p "$1" && tar -C "$W" --exclude=./bin --exclude=./dist --exclude=./.git -cf - . | tar -C "$1" -xf -; }

GOVER=$(go env GOVERSION); PLAT="$(go env GOOS)/$(go env GOARCH)"

# A tiny JSON reader, so the checks don't depend on jq or python.
mkdir -p "$T/jsonkv"
cat > "$T/jsonkv/main.go" <<'GO'
package main

import (
	"encoding/json"
	"fmt"
	"os"
	"sort"
)

func main() {
	var m map[string]any
	if err := json.NewDecoder(os.Stdin).Decode(&m); err != nil {
		fmt.Fprintln(os.Stderr, "not a JSON object:", err)
		os.Exit(1)
	}
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	for _, k := range keys {
		fmt.Printf("%s=%v\n", k, m[k])
	}
}
GO
( cd "$T/jsonkv" && go mod init verify/jsonkv >/dev/null 2>&1 && go build -o "$T/jsonkv.bin" . ) || unrunnable "could not build the verify helper."

# check_version <binary> <version> <commit> <date> <modified>
check_version() {
    local bin=$1 v=$2 c=$3 d=$4 m=$5 what=$6 got want
    "$bin" version -json >"$T/vj" 2>"$T/ve" || { show "$T/ve"; fail "$what: 'shipit version -json' exited non-zero."; }
    "$T/jsonkv.bin" <"$T/vj" >"$T/kv" 2>&1 || { show "$T/vj"; fail "$what: 'shipit version -json' did not print a JSON object."; }
    want=$(printf 'commit=%s\ndate=%s\ngo=%s\nmodified=%s\nplatform=%s\nversion=%s' "$c" "$d" "$GOVER" "$m" "$PLAT" "$v")
    got=$(cat "$T/kv")
    [ "$got" = "$want" ] || fail "$what: 'shipit version -json' reported
$(echo "$got" | sed 's/^/    /')
  want
$(echo "$want" | sed 's/^/    /')"
    got=$("$bin" version 2>&1)
    want="shipit $v (commit $c, built $d, $GOVER $PLAT)"
    [ "$got" = "$want" ] || fail "$what: 'shipit version' printed '$got', want '$want'."
}

SRC="$T/src"; copy_src "$SRC"; cd "$SRC"
info "gofmt, go vet, go test -race"
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }
go test -race -count=1 ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go test fails."; }

info "plain build, no VCS information"
go build -buildvcs=false -o "$T/plain" ./cmd/shipit >"$T/.out" 2>&1 || { show "$T/.out"; fail "go build ./cmd/shipit failed."; }
check_version "$T/plain" dev unknown unknown false "plain build"
"$T/plain" >/dev/null 2>&1; rc=$?
[ $rc = 2 ] || fail "shipit with no command exited $rc, want 2."
"$T/plain" frobnicate >/dev/null 2>&1; rc=$?
[ $rc = 2 ] || fail "'shipit frobnicate' exited $rc, want 2."

info "build with -ldflags -X"
go build -buildvcs=false -ldflags "-X main.version=v9.8.7-rc.1 -X main.commit=0123abc -X main.date=2026-03-04T05:06:07Z" \
    -o "$T/ld" ./cmd/shipit >"$T/.out" 2>&1 || { show "$T/.out"; fail "go build with -ldflags failed."; }
check_version "$T/ld" v9.8.7-rc.1 0123abc 2026-03-04T05:06:07Z false "-ldflags build"

info "build inside a tagged git repository"
G=(git -c user.name=verify -c user.email=verify@example.com -c commit.gpgsign=false -c tag.gpgsign=false -c core.hooksPath=/dev/null)
R1="$T/checkout-one"; copy_src "$R1"; cd "$R1"
git init -q . && "${G[@]}" add -A \
  && GIT_AUTHOR_DATE=2026-01-02T03:04:05Z GIT_COMMITTER_DATE=2026-01-02T03:04:05Z "${G[@]}" commit -qm "release" \
  && "${G[@]}" tag v1.2.3 || unrunnable "could not create a git repository for the test."
REV=$(git rev-parse HEAD)
[ -z "$(git status --porcelain)" ] || unrunnable "the test repository is not clean after committing."
go build -o "$T/vcs" ./cmd/shipit >"$T/.out" 2>&1 || { show "$T/.out"; fail "go build in a git repository failed."; }
git status --porcelain >"$T/st"; [ -s "$T/st" ] && { show "$T/st"; fail "go build left files that git sees as changes."; }
check_version "$T/vcs" v1.2.3 "$REV" 2026-01-02T03:04:05Z false "build in a git repo, no -ldflags"
echo "// local change" >> "$(find ./cmd/shipit -name '*.go' | head -1)"
go build -o "$T/vcs-dirty" ./cmd/shipit >"$T/.out" 2>&1 || { show "$T/.out"; fail "go build of a modified tree failed."; }
check_version "$T/vcs-dirty" v1.2.3+dirty "$REV" 2026-01-02T03:04:05Z true "build with uncommitted changes"
git checkout -q -- . 

info "make build"
make build >"$T/.out" 2>&1 || { show "$T/.out"; fail "make build failed."; }
[ -x bin/shipit ] || fail "make build did not produce bin/shipit."
check_version bin/shipit v1.2.3 "$REV" 2026-01-02T03:04:05Z false "make build"
go version -m bin/shipit >"$T/m1" 2>&1
grep -q -- '-trimpath=true' "$T/m1" || fail "bin/shipit was not built with -trimpath."
grep -q 'CGO_ENABLED=0' "$T/m1" || fail "bin/shipit was not built with CGO_ENABLED=0."
sum1=$(sha256sum bin/shipit | cut -d' ' -f1)

info "make build with VCS stamping off (GOFLAGS=-buildvcs=false, as in many container builds)"
R0="$T/no-vcs-stamp"; cp -R "$R1" "$R0"
( cd "$R0" && GOFLAGS=-buildvcs=false make build ) >"$T/.out" 2>&1 || { show "$T/.out"; fail "GOFLAGS=-buildvcs=false make build failed."; }
check_version "$R0/bin/shipit" v1.2.3 "$REV" 2026-01-02T03:04:05Z false "GOFLAGS=-buildvcs=false make build (only -ldflags -X can supply the values)"

info "make build again, and in a second checkout"
make build >"$T/.out" 2>&1 || { show "$T/.out"; fail "a second make build failed."; }
go version -m bin/shipit >"$T/m2" 2>&1
[ "$(sha256sum bin/shipit | cut -d' ' -f1)" = "$sum1" ] || fail "running make build twice gave different binaries. What changed (go version -m, first vs second):
$(diff "$T/m1" "$T/m2" | sed 's/^/    /')"
R2="$T/elsewhere/checkout-two"; mkdir -p "$T/elsewhere"
git clone -q "$R1" "$R2" || unrunnable "git clone failed."
( cd "$R2" && make build ) >"$T/.out" 2>&1 || { show "$T/.out"; fail "make build failed in a fresh clone."; }
go version -m "$R2/bin/shipit" >"$T/m3" 2>&1
[ "$(sha256sum "$R2/bin/shipit" | cut -d' ' -f1)" = "$sum1" ] || fail "make build in two checkouts of the same commit gave different binaries. What changed (go version -m):
$(diff "$T/m1" "$T/m3" | sed 's/^/    /')"

info "make cross"
make cross >"$T/.out" 2>&1 || { show "$T/.out"; fail "make cross failed."; }
for p in linux-amd64 linux-arm64 darwin-arm64 windows-amd64.exe; do
    f="dist/shipit-$p"; [ -f "$f" ] || fail "make cross did not produce $f."
    os=${p%%-*}; arch=${p#*-}; arch=${arch%.exe}
    go version -m "$f" >"$T/mx" 2>&1 || fail "$f is not a Go binary go version -m can read."
    grep -q "GOOS=$os" "$T/mx" && grep -q "GOARCH=$arch" "$T/mx" || fail "$f is not built for $os/$arch."
    grep -q 'CGO_ENABLED=0' "$T/mx" && grep -q -- '-trimpath=true' "$T/mx" || fail "$f is not built with CGO_ENABLED=0 and -trimpath."
done
if [ "$PLAT" = linux/amd64 ]; then
    check_version dist/shipit-linux-amd64 v1.2.3 "$REV" 2026-01-02T03:04:05Z false "dist/shipit-linux-amd64"
fi

info "build tags"
go build -o "$T/notag" ./cmd/shipit >/dev/null 2>&1
"$T/notag" debug >/dev/null 2>&1; rc=$?
[ $rc = 2 ] || fail "without -tags debugtools, 'shipit debug' exited $rc; the command must not exist (exit 2)."
go build -tags debugtools -o "$T/dbg" ./cmd/shipit >"$T/.out" 2>&1 || { show "$T/.out"; fail "go build -tags debugtools failed."; }
"$T/dbg" debug >"$T/dbgout" 2>&1 || { show "$T/dbgout"; fail "'shipit debug' (built with -tags debugtools) exited non-zero."; }
grep -qx "vcs.revision=$REV" "$T/dbgout" && grep -qx "GOOS=$(go env GOOS)" "$T/dbgout" && grep -qx '\-tags=debugtools' "$T/dbgout" \
    || { show "$T/dbgout"; fail "'shipit debug' must print every build setting as key=value (want lines like vcs.revision=$REV, GOOS=$(go env GOOS), -tags=debugtools)."; }

info "make lint is a real gate"
make lint >"$T/.out" 2>&1 || { show "$T/.out"; fail "make lint fails on your own (clean) code."; }
L1="$T/lint-fmt"; cp -R "$R1" "$L1"
printf 'package main\n\nfunc   zzVerifyUnformatted( )   {}\n' > "$L1/cmd/shipit/zz_verify_fmt.go"
( cd "$L1" && make lint ) >/dev/null 2>&1 && fail "make lint passed although cmd/shipit/zz_verify_fmt.go is not gofmt-formatted. (What exit status does gofmt -l return?)"
L2="$T/lint-vet"; cp -R "$R1" "$L2"
printf 'package main\n\nimport "fmt"\n\nfunc zzVerifyVet() { fmt.Printf("%%d\\n", "not a number") }\n' > "$L2/cmd/shipit/zz_verify_vet.go"
( cd "$L2" && make lint ) >/dev/null 2>&1 && fail "make lint passed although go vet reports a Printf error in cmd/shipit/zz_verify_vet.go."

info "make clean"
make clean >"$T/.out" 2>&1 || { show "$T/.out"; fail "make clean failed."; }
[ ! -e bin ] && [ ! -e dist ] || fail "make clean left bin/ or dist/ behind."

pass "shipit knows exactly which build it is, and the Makefile builds it the same way every time."
