#!/usr/bin/env bash
# Grades the sweep tool in work/. Everything runs on a temporary copy:
#   1. gofmt, go vet, go test -race (your own tests, if any)
#   2. sweep is built, and a checker program (written below) generates directory trees with
#      old and new files, symlinks pointing outside the root, an unreadable directory and
#      state files, runs sweep against them, and checks stdout, exit codes, what is left on
#      disk (inside and outside the root) and how the state file was written.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt
require_cmd touch

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
export GOTOOLCHAIN=local

T=$(mktemp -d); trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT
mkdir -p "$T/src" && cp -R "$W/." "$T/src/"
cd "$T/src"
show() { sed 's/^/    /' "$1" | head -n 25 >&2; }

info "gofmt, go vet, go test -race"
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }
go test -race -count=1 ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go test fails."; }
go build -o "$T/sweep" . >"$T/.out" 2>&1 || { show "$T/.out"; fail "go build -o sweep . failed (the main package must be at the root of work/)."; }

mkdir -p "$T/checker"
cat > "$T/checker/main.go" <<'GO'
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"sort"
	"strings"
	"syscall"
	"time"
)

var sweep, base string
var now = time.Now()

func failf(format string, a ...any) {
	fmt.Fprintf(os.Stderr, format+"\n", a...)
	os.Exit(1)
}

func must(err error) {
	if err != nil {
		fmt.Fprintln(os.Stderr, "checker setup:", err)
		os.Exit(2)
	}
}

// file creates dir/rel with size bytes and an mtime age ago.
func file(dir, rel string, size int, age time.Duration) {
	p := filepath.Join(dir, rel)
	must(os.MkdirAll(filepath.Dir(p), 0o755))
	must(os.WriteFile(p, bytes.Repeat([]byte("x"), size), 0o644))
	t := now.Add(-age)
	must(os.Chtimes(p, t, t))
}

// symlink creates link -> target and makes the LINK ITSELF look old.
func symlink(target, link string, age time.Duration) {
	must(os.MkdirAll(filepath.Dir(link), 0o755))
	must(os.Symlink(target, link))
	ts := fmt.Sprintf("@%d", now.Add(-age).Unix())
	must(exec.Command("touch", "-h", "-d", ts, link).Run())
}

type line struct {
	Path   string `json:"path"`
	Reason string `json:"reason"`
	Bytes  int64  `json:"bytes"`
}

type result struct {
	lines  []line
	stderr string
	code   int
}

func run(args ...string) result {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, sweep, args...)
	var out, errb bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errb
	err := cmd.Run()
	if ctx.Err() != nil {
		failf("sweep %s did not finish within 30s.", strings.Join(args, " "))
	}
	r := result{stderr: errb.String()}
	var ee *exec.ExitError
	if errors.As(err, &ee) {
		r.code = ee.ExitCode()
	} else if err != nil {
		failf("could not run sweep: %v", err)
	}
	for _, l := range strings.Split(strings.TrimRight(out.String(), "\n"), "\n") {
		if l == "" {
			continue
		}
		var m map[string]any
		if err := json.Unmarshal([]byte(l), &m); err != nil {
			failf("sweep %s wrote a stdout line that is not one JSON object (%v):\n    %s", strings.Join(args, " "), err, l)
		}
		var x line
		dec := json.NewDecoder(strings.NewReader(l))
		dec.DisallowUnknownFields()
		if err := dec.Decode(&x); err != nil {
			failf("stdout line %s: %v (want exactly the keys path, reason, bytes)", l, err)
		}
		r.lines = append(r.lines, x)
	}
	return r
}

func show(ls []line) string {
	var b strings.Builder
	for _, l := range ls {
		fmt.Fprintf(&b, "\n      %s %s %d", l.Reason, l.Path, l.Bytes)
	}
	if b.Len() == 0 {
		return "\n      (nothing)"
	}
	return b.String()
}

func wantLines(desc string, r result, want []line) {
	if !reflect.DeepEqual(r.lines, want) && !(len(r.lines) == 0 && len(want) == 0) {
		failf("%s: stdout lines (reason path bytes) were:%s\n    want, in this order:%s\n    stderr:\n%s", desc, show(r.lines), show(want), r.stderr)
	}
}

func exists(p string) bool { _, err := os.Lstat(p); return err == nil }

func mustExist(desc string, paths ...string) {
	for _, p := range paths {
		if !exists(p) {
			failf("%s: %s should still exist, but it is gone", desc, strings.TrimPrefix(p, base+"/"))
		}
	}
}

func mustBeGone(desc string, paths ...string) {
	for _, p := range paths {
		if exists(p) {
			failf("%s: %s should have been deleted, but it is still there", desc, strings.TrimPrefix(p, base+"/"))
		}
	}
}

type state struct {
	Runs         *int64  `json:"runs"`
	LastRun      *string `json:"last_run"`
	DeletedFiles *int64  `json:"deleted_files"`
	DeletedBytes *int64  `json:"deleted_bytes"`
}

func readState(desc, p string, runs, files, nbytes int64) uint64 {
	fi, err := os.Stat(p)
	if err != nil {
		failf("%s: state file %s: %v", desc, filepath.Base(p), err)
	}
	if fi.Mode().Perm() != 0o600 {
		failf("%s: state file mode is %v, want -rw------- (0600)", desc, fi.Mode().Perm())
	}
	data, _ := os.ReadFile(p)
	var s state
	if err := json.Unmarshal(data, &s); err != nil {
		failf("%s: state file is not valid JSON (%v): %s", desc, err, data)
	}
	if s.Runs == nil || s.LastRun == nil || s.DeletedFiles == nil || s.DeletedBytes == nil {
		failf("%s: state file must have runs, last_run, deleted_files and deleted_bytes: %s", desc, data)
	}
	if *s.Runs != runs || *s.DeletedFiles != files || *s.DeletedBytes != nbytes {
		failf("%s: state file has runs=%d deleted_files=%d deleted_bytes=%d, want %d, %d, %d", desc, *s.Runs, *s.DeletedFiles, *s.DeletedBytes, runs, files, nbytes)
	}
	t, err := time.Parse(time.RFC3339, *s.LastRun)
	if err != nil || !strings.HasSuffix(*s.LastRun, "Z") {
		failf("%s: last_run %q is not an RFC 3339 time in UTC", desc, *s.LastRun)
	}
	if d := time.Since(t); d < -5*time.Second || d > 2*time.Minute {
		failf("%s: last_run %s is not the time of the run", desc, *s.LastRun)
	}
	ents, _ := os.ReadDir(filepath.Dir(p))
	if len(ents) != 1 {
		var names []string
		for _, e := range ents {
			names = append(names, e.Name())
		}
		failf("%s: the state file's directory should hold only the state file, found %v (temporary files left behind?)", desc, names)
	}
	return fi.Sys().(*syscall.Stat_t).Ino
}

func main() {
	sweep, base = os.Args[1], os.Args[2]
	const h, d = time.Hour, 24 * time.Hour

	// ---------- the main tree
	root := filepath.Join(base, "logs")
	out := filepath.Join(base, "outside")
	file(out, "target.log", 7777, 100*d)
	file(out, "dir/ancient.log", 8888, 200*d)
	file(root, "api/app.log", 100, 1*h)
	file(root, "api/app.log.1", 200, 48*h)
	file(root, "api/app.log.2", 300, 5*d)
	file(root, "api/app.log.3.gz", 400, 10*d)
	file(root, "api/notes.txt", 500, 30*d)
	file(root, "web/access.log", 1000, 1*h)
	file(root, "web/access.log.1", 2000, 4*d)
	file(root, "web/error.log", 50, 50*h)
	file(root, "deep/a/b/c/x.log", 10, 20*d)
	symlink("../outside/dir", filepath.Join(root, "archive.logs"), 300*d)
	symlink("../../outside/target.log", filepath.Join(root, "api/linked.log"), 300*d)
	p := func(rel string) string { return filepath.Join(root, rel) }
	ageLines := []line{
		{"api/app.log.2", "age", 300},
		{"api/app.log.3.gz", "age", 400},
		{"deep/a/b/c/x.log", "age", 10},
		{"web/access.log.1", "age", 2000},
	}
	untouchable := []string{p("api/notes.txt"), p("archive.logs"), p("api/linked.log"),
		filepath.Join(out, "target.log"), filepath.Join(out, "dir/ancient.log")}

	stateDir := filepath.Join(base, "state")
	must(os.MkdirAll(stateDir, 0o755))
	stateFile := filepath.Join(stateDir, "sweep.json")

	// 1. dry run changes nothing
	r := run("-max-age", "72h", "-dry-run", "-state", stateFile, root)
	if r.code != 0 {
		failf("sweep -max-age 72h -dry-run: exit %d, want 0. stderr:\n%s", r.code, r.stderr)
	}
	wantLines("-max-age 72h -dry-run", r, ageLines)
	mustExist("after -dry-run", p("api/app.log.2"), p("api/app.log.3.gz"), p("deep/a/b/c/x.log"), p("web/access.log.1"))
	mustExist("after -dry-run (symlinks and files outside the root are never touched)", untouchable...)
	if exists(stateFile) {
		failf("-dry-run wrote the state file; a dry run must not change anything on disk")
	}

	// 2. age + size, real run, new state file
	r = run("-max-age", "72h", "-max-total", "1200", "-state", stateFile, root)
	if r.code != 0 {
		failf("sweep -max-age 72h -max-total 1200: exit %d, want 0. stderr:\n%s", r.code, r.stderr)
	}
	wantLines("-max-age 72h -max-total 1200", r, append(append([]line{}, ageLines...),
		line{"web/error.log", "size", 50}, line{"api/app.log.1", "size", 200}))
	mustBeGone("-max-age 72h -max-total 1200", p("api/app.log.2"), p("api/app.log.3.gz"), p("deep/a/b/c/x.log"),
		p("web/access.log.1"), p("web/error.log"), p("api/app.log.1"))
	mustExist("-max-age 72h -max-total 1200", p("api/app.log"), p("web/access.log"), p("deep/a/b/c"))
	mustExist("-max-age 72h -max-total 1200 (symlinks and files outside the root are never touched)", untouchable...)
	ino1 := readState("first real run", stateFile, 1, 6, 2960)

	// 3. second run: nothing to do, runs increments, file is replaced (new inode)
	r = run("-max-age", "72h", "-max-total", "1200", "-state", stateFile, root)
	if r.code != 0 {
		failf("second run: exit %d, want 0. stderr:\n%s", r.code, r.stderr)
	}
	wantLines("second run (nothing left to delete)", r, nil)
	ino2 := readState("second run", stateFile, 2, 0, 0)
	if ino1 == ino2 {
		failf("the state file was rewritten in place (same inode). Write a temporary file next to it and rename it over the old one, so a reader never sees a partial file.")
	}

	// 4. corrupt state file: exit 2, untouched, nothing deleted
	file(root, "api/stale.log", 5, 9*d)
	must(os.WriteFile(stateFile, []byte("{\"runs\": 4,"), 0o600))
	r = run("-max-age", "72h", "-state", stateFile, root)
	if r.code != 2 {
		failf("with a state file that is not valid JSON: exit %d, want 2", r.code)
	}
	if data, _ := os.ReadFile(stateFile); string(data) != "{\"runs\": 4," {
		failf("a corrupt state file must be left untouched, but it now holds: %s", data)
	}
	mustExist("with a corrupt state file (nothing may be deleted)", p("api/stale.log"))
	if len(r.lines) != 0 {
		failf("with a corrupt state file, stdout must be empty, got:%s", show(r.lines))
	}

	// 5. size policy only: ties broken by path; pattern
	root2 := filepath.Join(base, "ties")
	tie := 3 * h
	file(root2, "b/x.log", 100, tie)
	file(root2, "a/x.log", 100, tie)
	file(root2, "c.log", 100, tie)
	file(root2, "z.log.gz", 100, 30*d)
	file(root2, "keep.txt", 100000, 90*d)
	r = run("-max-total", "150", "-pattern", "*.log", root2)
	if r.code != 0 {
		failf("-max-total 150 -pattern '*.log': exit %d, want 0. stderr:\n%s", r.code, r.stderr)
	}
	wantLines("-max-total 150 -pattern '*.log' (three equally old 100-byte files)", r, []line{{"a/x.log", "size", 100}, {"b/x.log", "size", 100}})
	r = run("-max-age", "24h", "-pattern", "*.gz", root2)
	wantLines("-max-age 24h -pattern '*.gz'", r, []line{{"z.log.gz", "age", 100}})
	mustExist("-pattern", filepath.Join(root2, "keep.txt"), filepath.Join(root2, "c.log"))

	// 6. unreadable directory: warn, carry on, exit 1
	if os.Geteuid() != 0 {
		root3 := filepath.Join(base, "locked")
		file(root3, "private/old.log", 10, 30*d)
		file(root3, "public/old.log", 20, 30*d)
		must(os.Chmod(filepath.Join(root3, "private"), 0))
		r = run("-max-age", "1h", root3)
		os.Chmod(filepath.Join(root3, "private"), 0o755)
		if r.code != 1 {
			failf("with an unreadable subdirectory: exit %d, want 1 (finish the run, then report the failure). stderr:\n%s", r.code, r.stderr)
		}
		wantLines("with an unreadable subdirectory", r, []line{{"public/old.log", "age", 20}})
		mustBeGone("with an unreadable subdirectory (the rest of the tree is still cleaned)", filepath.Join(root3, "public/old.log"))
		if strings.TrimSpace(r.stderr) == "" {
			failf("with an unreadable subdirectory: nothing was written to stderr")
		}
	}

	// 7. usage errors
	aFile := filepath.Join(root, "api/app.log")
	usage := [][]string{
		{},
		{root},
		{"-max-age", "72h"},
		{"-max-age", "72h", filepath.Join(base, "no-such-dir")},
		{"-max-age", "72h", aFile},
		{"-max-age", "soon", root},
		{"-max-total", "lots", root},
		{"-max-age", "72h", "-pattern", "[", root},
		{"-max-age", "72h", root, root2},
	}
	for _, args := range usage {
		r = run(args...)
		if r.code != 2 {
			failf("sweep %s: exit %d, want 2 (usage problem)", strings.Join(args, " "), r.code)
		}
		if len(r.lines) != 0 {
			failf("sweep %s: a usage error must not delete or print anything on stdout", strings.Join(args, " "))
		}
	}
	mustExist("after the usage-error runs", aFile)

	var left []string
	filepath.WalkDir(out, func(path string, d os.DirEntry, err error) error {
		if err == nil && !d.IsDir() {
			left = append(left, path)
		}
		return nil
	})
	sort.Strings(left)
	if len(left) != 2 {
		failf("files outside the root were touched: %v", left)
	}
}
GO
( cd "$T/checker" && go mod init verify/checker >/dev/null 2>&1 && go build -o "$T/checker.bin" . ) >"$T/.out" 2>&1 \
    || { show "$T/.out"; unrunnable "could not build the verify checker."; }

info "running sweep against generated trees"
mkdir -p "$T/data"
"$T/checker.bin" "$T/sweep" "$T/data" 2>"$T/.out"; rc=$?
[ $rc = 2 ] && { show "$T/.out"; unrunnable "the checker could not build its test trees."; }
[ $rc = 0 ] || { show "$T/.out"; fail "sweep does not meet the contract."; }

pass "sweep applies both policies in the right order, stays inside its root, and replaces its state file atomically."
