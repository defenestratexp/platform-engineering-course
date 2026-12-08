#!/usr/bin/env bash
# Grades work/release.sh. Everything runs on temporary copies of work/ (without dist/):
#   1. gofmt and go vet
#   2. work/ is committed into two fresh git repositories at different paths, with a fixed
#      author and date, so both have the same commit hash
#   3. release.sh without VERSION must fail and build nothing
#   4. VERSION=... release.sh runs in both copies; each dist/ must hold exactly the four
#      binaries and a SHA256SUMS that sha256sum -c accepts
#   5. the two runs must be byte-identical (reproducible builds)
#   6. go version -m: -trimpath=true, CGO_ENABLED=0, the right GOOS/GOARCH, the commit, and
#      vcs.modified=false; each binary carries the version string
#   7. file(1) must report the right format and architecture for each binary
#   8. the linux binary for this machine is run: version and paths
#   9. a plain go build outside git reports version dev and commit unknown
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt
require_cmd git
require_cmd file "Install it with your package manager (the package is usually called 'file')."
require_cmd sha256sum
require_cmd tar
require_cmd cmp
[ "$(uname -s)" = Linux ] || unrunnable "this check runs the linux binary it builds, so it needs Linux."

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
[ -f "$W/release.sh" ] || fail "work/release.sh does not exist."
export GOTOOLCHAIN=local LC_ALL=C
unset GOFLAGS GOOS GOARCH CGO_ENABLED

VERSION_UNDER_TEST="v1.4.2-ci.7"
case "$(go env GOHOSTARCH)" in
    amd64) HOSTBIN=opsinfo_linux_amd64 ;;
    arm64) HOSTBIN=opsinfo_linux_arm64 ;;
    *) unrunnable "this machine is neither amd64 nor arm64, so none of the binaries can run here." ;;
esac

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
show() { sed 's/^/    /' "$1" | head -n 25 >&2; }

# A clean, identical git commit of work/ (minus dist/) in a directory.
commit_copy() {
    local dst=$1
    mkdir -p "$dst"
    tar -C "$W" --exclude=./dist -cf - . | tar -C "$dst" -xf - || unrunnable "could not copy work/."
    rm -rf "$dst/.git"
    (
        cd "$dst" || exit 1
        export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
        export GIT_AUTHOR_NAME="Release Check" GIT_AUTHOR_EMAIL="release@example.com"
        export GIT_COMMITTER_NAME="Release Check" GIT_COMMITTER_EMAIL="release@example.com"
        export GIT_AUTHOR_DATE="2026-01-15T12:00:00Z" GIT_COMMITTER_DATE="2026-01-15T12:00:00Z"
        git init -q -b main . && git add -A && git commit -q -m "release check"
    ) >"$T/.out" 2>&1 || { show "$T/.out"; unrunnable "could not create a git repository for the check."; }
}

# --------------------------------------------------------------- 1. hygiene ----
mkdir -p "$T/plain" && tar -C "$W" --exclude=./dist --exclude=./.git -cf - . | tar -C "$T/plain" -xf -
cd "$T/plain" || unrunnable "could not copy work/."
info "gofmt and go vet"
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }

# ----------------------------------------------------- 2. two identical commits ----
A="$T/one/opsinfo"
B="$T/two/builds/somewhere-else/src"
commit_copy "$A"
commit_copy "$B"
REV=$(git -C "$A" rev-parse HEAD)
[ "$REV" = "$(git -C "$B" rev-parse HEAD)" ] || unrunnable "the two check repositories got different commit hashes."

# ------------------------------------------------------- 3. VERSION is required ----
info "release.sh without VERSION"
( cd "$A" && env -u VERSION bash ./release.sh ) >"$T/.out" 2>&1 && fail "release.sh succeeded without VERSION set; it must refuse."
if ls "$A"/dist/opsinfo_* >/dev/null 2>&1; then
    fail "release.sh without VERSION exited non-zero but still left binaries in dist/."
fi
rm -rf "$A/dist"

# ----------------------------------------------------------------- 4. builds ----
EXPECTED="SHA256SUMS opsinfo_darwin_arm64 opsinfo_linux_amd64 opsinfo_linux_arm64 opsinfo_windows_amd64.exe"
for dir in "$A" "$B"; do
    info "VERSION=$VERSION_UNDER_TEST ./release.sh in ${dir#"$T"/}"
    ( cd "$dir" && VERSION="$VERSION_UNDER_TEST" timeout 600 bash ./release.sh ) >"$T/.out" 2>&1 \
        || { show "$T/.out"; fail "release.sh exited non-zero."; }
    [ -d "$dir/dist" ] || fail "release.sh did not create dist/."
    got=$(cd "$dir/dist" && ls -A | sort | tr '\n' ' ' | sed 's/ $//')
    [ "$got" = "$EXPECTED" ] || fail "dist/ holds [$got]; want exactly [$EXPECTED]."
    ( cd "$dir/dist" && sha256sum -c --strict SHA256SUMS ) >"$T/.out" 2>&1 \
        || { show "$T/.out"; fail "sha256sum -c SHA256SUMS fails in dist/."; }
    n=$(grep -c . "$dir/dist/SHA256SUMS")
    [ "$n" = 4 ] || fail "SHA256SUMS has $n lines; want one per binary (4)."
    for f in opsinfo_darwin_arm64 opsinfo_linux_amd64 opsinfo_linux_arm64 opsinfo_windows_amd64.exe; do
        grep -qE "^[0-9a-f]{64}  \*?$f\$" "$dir/dist/SHA256SUMS" \
            || fail "SHA256SUMS has no line for $f (want the sha256sum format: HASH, two spaces, the file name relative to dist/)."
    done
done

# ---------------------------------------------------------- 5. reproducible ----
info "reproducibility: comparing the two runs"
differ=""
for f in opsinfo_darwin_arm64 opsinfo_linux_amd64 opsinfo_linux_arm64 opsinfo_windows_amd64.exe SHA256SUMS; do
    cmp -s "$A/dist/$f" "$B/dist/$f" || differ="$differ $f"
done
[ -z "$differ" ] || fail "two builds of the same commit in different directories differ:$differ. Something path- or time-dependent is getting into the binaries."

# ------------------------------------------------------------ 6. build info ----
info "build settings (go version -m)"
for f in opsinfo_darwin_arm64 opsinfo_linux_amd64 opsinfo_linux_arm64 opsinfo_windows_amd64.exe; do
    t=${f#opsinfo_}; t=${t%.exe}; os=${t%_*}; arch=${t#*_}
    go version -m "$A/dist/$f" >"$T/m" 2>&1 || { show "$T/m"; fail "go version -m cannot read $f."; }
    for want in "-trimpath=true" "CGO_ENABLED=0" "GOOS=$os" "GOARCH=$arch" "vcs.revision=$REV" "vcs.modified=false"; do
        grep -qE "^[[:space:]]+build[[:space:]]+$(printf '%s' "$want" | sed 's/[.]/\\./g')\$" "$T/m" \
            || { show "$T/m"; fail "$f: go version -m has no build setting $want."; }
    done
    grep -aqF "$VERSION_UNDER_TEST" "$A/dist/$f" || fail "$f does not contain the version string $VERSION_UNDER_TEST. Set it at link time."
done

# ---------------------------------------------------------------- 7. file(1) ----
info "file types"
check_type() {
    local f=$1; shift
    local desc; desc=$(file -b "$A/dist/$f")
    for want in "$@"; do
        case "$desc" in *"$want"*) ;; *) fail "file says $f is '$desc'; want it to mention '$want'." ;; esac
    done
}
check_type opsinfo_linux_amd64 "ELF 64-bit" "x86-64" "statically linked"
check_type opsinfo_linux_arm64 "ELF 64-bit" "aarch64" "statically linked"
check_type opsinfo_darwin_arm64 "Mach-O 64-bit" "arm64"
check_type opsinfo_windows_amd64.exe "PE32+" "x86-64"

# --------------------------------------------------------------------- 8. run ----
info "running dist/$HOSTBIN"
GOVER=$(go env GOVERSION)
want=$(printf 'opsinfo %s\ncommit: %s\nmodified: false\ngo: %s\nplatform: linux/%s' "$VERSION_UNDER_TEST" "$REV" "$GOVER" "$(go env GOHOSTARCH)")
got=$("$A/dist/$HOSTBIN" version 2>"$T/.out") || { show "$T/.out"; fail "$HOSTBIN version exited non-zero."; }
[ "$got" = "$want" ] || fail "$HOSTBIN version printed:
$got
want:
$want"
got=$(env -i HOME=/home/someone XDG_DATA_HOME=/srv/data "$A/dist/$HOSTBIN" paths 2>&1)
[ "$got" = "data: /srv/data/opsinfo" ] || fail "$HOSTBIN paths with XDG_DATA_HOME=/srv/data printed '$got'; want 'data: /srv/data/opsinfo'."
got=$(env -i HOME=/home/someone "$A/dist/$HOSTBIN" paths 2>&1)
[ "$got" = "data: /home/someone/.local/share/opsinfo" ] || fail "$HOSTBIN paths with only HOME set printed '$got'."

# ------------------------------------------------------------ 9. plain build ----
info "a plain go build outside version control"
( cd "$T/plain" && go build -o "$T/opsinfo-plain" . ) >"$T/.out" 2>&1 || { show "$T/.out"; fail "a plain go build of work/ failed."; }
want=$(printf 'opsinfo dev\ncommit: unknown\nmodified: unknown\ngo: %s\nplatform: linux/%s' "$GOVER" "$(go env GOHOSTARCH)")
got=$("$T/opsinfo-plain" version 2>&1)
[ "$got" = "$want" ] || fail "a plain build (no git, no linker flags) printed:
$got
want:
$want"

pass "release.sh builds four static, reproducible, version-stamped binaries with checksums, and each one reports where it came from."
