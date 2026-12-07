#!/usr/bin/env bash
# Grades the hc health checker in work/. Everything runs on a temporary copy:
#   1. gofmt, go vet, go test -race (your own tests, if any)
#   2. hc is built, and a checker program (written below) starts a local HTTP test server
#      with healthy, failing, redirecting, huge, hanging and stalling endpoints, runs hc
#      against it in several ways, and checks the JSON lines, exit codes, timing and how
#      many TCP connections hc opened.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
export GOTOOLCHAIN=local

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/src" && cp -R "$W/." "$T/src/"
cd "$T/src"
show() { sed 's/^/    /' "$1" | head -n 25 >&2; }

info "gofmt, go vet, go test -race"
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }
go test -race -count=1 ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go test fails."; }
go build -o "$T/hc" . >"$T/.out" 2>&1 || { show "$T/.out"; fail "go build -o hc . failed (the main package must be at the root of work/)."; }

mkdir -p "$T/checker"
cat > "$T/checker/main.go" <<'GO'
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"os/exec"
	"strings"
	"sync/atomic"
	"time"
)

var hc string
var newConns atomic.Int64

func failf(format string, a ...any) {
	fmt.Fprintf(os.Stderr, format+"\n", a...)
	os.Exit(1)
}

func server() (string, func()) {
	mux := http.NewServeMux()
	mux.HandleFunc("/ok", func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, "ok\n") })
	mux.HandleFunc("/fail", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusServiceUnavailable)
		fmt.Fprint(w, "down\n")
	})
	mux.HandleFunc("/redirect", func(w http.ResponseWriter, r *http.Request) { http.Redirect(w, r, "/ok", http.StatusFound) })
	mux.HandleFunc("/big", func(w http.ResponseWriter, r *http.Request) {
		w.Write(bytes.Repeat([]byte("x"), 2<<20))
	})
	mux.HandleFunc("/slow", func(w http.ResponseWriter, r *http.Request) {
		select {
		case <-r.Context().Done():
		case <-time.After(60 * time.Second):
		}
	})
	mux.HandleFunc("/stall-body", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Length", "1000")
		w.WriteHeader(http.StatusOK)
		w.Write([]byte("partial"))
		w.(http.Flusher).Flush()
		select {
		case <-r.Context().Done():
		case <-time.After(60 * time.Second):
		}
	})
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		fmt.Fprintln(os.Stderr, "cannot listen:", err)
		os.Exit(2)
	}
	srv := &http.Server{Handler: mux, ConnState: func(c net.Conn, s http.ConnState) {
		if s == http.StateNew {
			newConns.Add(1)
		}
	}}
	go srv.Serve(ln)
	return "http://" + ln.Addr().String(), func() { srv.Close() }
}

type result struct {
	lines   []map[string]any
	stderr  string
	code    int
	elapsed time.Duration
}

func run(stdin string, args ...string) result {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, hc, args...)
	cmd.Stdin = strings.NewReader(stdin)
	var out, errb bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errb
	start := time.Now()
	err := cmd.Run()
	r := result{stderr: errb.String(), elapsed: time.Since(start)}
	if ctx.Err() != nil {
		failf("hc %s did not finish within 30s and was killed. Does every request have a timeout, including reading the body?", strings.Join(args, " "))
	}
	var ee *exec.ExitError
	if errors.As(err, &ee) {
		r.code = ee.ExitCode()
	} else if err != nil {
		failf("could not run hc: %v", err)
	}
	for _, l := range strings.Split(strings.TrimRight(out.String(), "\n"), "\n") {
		if l == "" {
			continue
		}
		var m map[string]any
		dec := json.NewDecoder(strings.NewReader(l))
		dec.UseNumber()
		if err := dec.Decode(&m); err != nil {
			failf("hc wrote a stdout line that is not one JSON object (%v):\n    %s", err, l)
		}
		r.lines = append(r.lines, m)
	}
	return r
}

func num(m map[string]any, k string) (int64, bool) {
	n, ok := m[k].(json.Number)
	if !ok {
		return 0, false
	}
	i, err := n.Int64()
	return i, err == nil
}

// check verifies one line. wantErr: "yes", "no".
func check(m map[string]any, url string, wantOK bool, wantStatus int64, wantErr string, wantLevel string) {
	desc := fmt.Sprintf("line for %s", url)
	for _, k := range []string{"time", "level", "msg", "url", "ok", "status", "bytes", "latency_ms"} {
		if _, ok := m[k]; !ok {
			failf("%s has no %q key: %v", desc, k, m)
		}
	}
	if m["msg"] != "check" {
		failf("%s: msg is %v, want \"check\"", desc, m["msg"])
	}
	if m["url"] != url {
		failf("%s: url is %v, want %q (lines must be in the same order as the targets)", desc, m["url"], url)
	}
	if ok, isBool := m["ok"].(bool); !isBool || ok != wantOK {
		failf("%s: ok is %v, want %v", desc, m["ok"], wantOK)
	}
	if s, isNum := num(m, "status"); !isNum || s != wantStatus {
		failf("%s: status is %v, want %d", desc, m["status"], wantStatus)
	}
	if lv := m["level"]; lv != wantLevel {
		failf("%s: level is %v, want %s", desc, lv, wantLevel)
	}
	if l, isNum := num(m, "latency_ms"); !isNum || l < 0 {
		failf("%s: latency_ms is %v, want a non-negative integer", desc, m["latency_ms"])
	}
	if b, isNum := num(m, "bytes"); !isNum || b < 0 {
		failf("%s: bytes is %v, want a non-negative integer", desc, m["bytes"])
	}
	e, has := m["error"]
	switch wantErr {
	case "yes":
		if s, _ := e.(string); !has || s == "" {
			failf("%s: want a non-empty \"error\" string, got %v", desc, e)
		}
	case "no":
		if has {
			failf("%s: there must be no \"error\" key when a response was received and read, got %v", desc, e)
		}
	}
}

func main() {
	hc = os.Args[1]
	dir := os.Args[2]
	base, stop := server()
	defer stop()
	write := func(name, content string) string {
		p := dir + "/" + name
		if err := os.WriteFile(p, []byte(content), 0o644); err != nil {
			failf("write %s: %v", p, err)
		}
		return p
	}

	// 1. mixed results, comments and blank lines
	targets := []string{base + "/ok", base + "/fail", base + "/redirect", base + "/big", "http://127.0.0.1:1/refused", "::not a url"}
	f := write("mixed.txt", "# inventory\n\n  "+targets[0]+"  \n"+targets[1]+"\n   # indented comment\n"+
		targets[2]+"\n\t"+targets[3]+"\n"+targets[4]+"\n"+targets[5]+"\n\n")
	r := run("", f)
	if len(r.lines) != len(targets) {
		failf("hc %s printed %d JSON lines, want %d (one per target; comments and blank lines skipped, whitespace trimmed). stderr:\n%s", "mixed.txt", len(r.lines), len(targets), r.stderr)
	}
	check(r.lines[0], targets[0], true, 200, "no", "INFO")
	if b, _ := num(r.lines[0], "bytes"); b != 3 {
		failf("line for /ok: bytes is %d, want 3 (the body is \"ok\\n\")", b)
	}
	check(r.lines[1], targets[1], false, 503, "no", "WARN")
	check(r.lines[2], targets[2], true, 200, "no", "INFO")
	check(r.lines[3], targets[3], true, 200, "no", "INFO")
	if b, _ := num(r.lines[3], "bytes"); b != 1<<20 {
		failf("line for /big (a 2 MiB body): bytes is %d, want %d (read at most 1 MiB)", b, 1<<20)
	}
	check(r.lines[4], targets[4], false, 0, "yes", "WARN")
	check(r.lines[5], targets[5], false, 0, "yes", "WARN")
	if r.code != 1 {
		failf("hc exited %d when some targets failed, want 1", r.code)
	}

	// 2. connection reuse
	var b strings.Builder
	for range 20 {
		b.WriteString(base + "/ok\n")
	}
	newConns.Store(0)
	r = run("", write("reuse.txt", b.String()))
	if r.code != 0 || len(r.lines) != 20 {
		failf("20 healthy targets: exit %d with %d lines, want exit 0 with 20 lines. stderr:\n%s", r.code, len(r.lines), r.stderr)
	}
	if n := newConns.Load(); n > 2 {
		failf("checking the same healthy URL 20 times opened %d TCP connections; with bodies read and closed, keep-alive should reuse one", n)
	}

	// 3. hanging endpoints with -timeout 1s
	targets = []string{base + "/slow", base + "/stall-body", base + "/ok"}
	r = run("", "-timeout", "1s", write("hang.txt", strings.Join(targets, "\n")+"\n"))
	if len(r.lines) != 3 {
		failf("-timeout 1s with a hanging endpoint: %d lines, want 3. stderr:\n%s", len(r.lines), r.stderr)
	}
	check(r.lines[0], targets[0], false, 0, "yes", "WARN")
	if l, _ := num(r.lines[0], "latency_ms"); l < 800 || l > 5000 {
		failf("/slow with -timeout 1s: latency_ms is %d, want about 1000", l)
	}
	check(r.lines[1], targets[1], false, 200, "yes", "WARN")
	check(r.lines[2], targets[2], true, 200, "no", "INFO")
	if r.code != 1 || r.elapsed > 10*time.Second {
		failf("-timeout 1s run: exit %d after %v, want exit 1 in a few seconds", r.code, r.elapsed.Round(time.Second))
	}

	// 4. the default timeout
	r = run(base+"/slow\n", "-")
	if len(r.lines) != 1 {
		failf("reading targets from stdin (-): %d lines, want 1. stderr:\n%s", len(r.lines), r.stderr)
	}
	check(r.lines[0], base+"/slow", false, 0, "yes", "WARN")
	if l, _ := num(r.lines[0], "latency_ms"); l < 4000 || l > 8000 {
		failf("/slow with the default timeout: latency_ms is %d, want about 5000", l)
	}

	// 5. stdin, usage errors
	r = run(base+"/ok\n", "-")
	if r.code != 0 || len(r.lines) != 1 {
		failf("hc - with one healthy target on stdin: exit %d, %d lines; want exit 0, 1 line", r.code, len(r.lines))
	}
	if r = run(""); r.code != 2 {
		failf("hc with no arguments exited %d, want 2", r.code)
	}
	if r = run("", dir+"/no-such-file.txt"); r.code != 2 {
		failf("hc with a missing targets file exited %d, want 2", r.code)
	}
	if r = run("", write("empty.txt", "# nothing here\n\n")); r.code != 2 {
		failf("hc with no targets in the file exited %d, want 2", r.code)
	}
	if r = run("", "-timeout", "soon", f); r.code != 2 {
		failf("hc -timeout soon exited %d, want 2", r.code)
	}
}
GO
( cd "$T/checker" && go mod init verify/checker >/dev/null 2>&1 && go build -o "$T/checker.bin" . ) >"$T/.out" 2>&1 \
    || { show "$T/.out"; unrunnable "could not build the verify checker."; }

info "running hc against a local test server (this takes about 15 seconds)"
mkdir -p "$T/data"
"$T/checker.bin" "$T/hc" "$T/data" 2>"$T/.out"; rc=$?
[ $rc = 2 ] && { show "$T/.out"; unrunnable "the test server could not start."; }
[ $rc = 0 ] || { show "$T/.out"; fail "hc does not meet the contract."; }

pass "hc times out, closes and reuses connections, caps bodies, and logs one JSON line per target."
