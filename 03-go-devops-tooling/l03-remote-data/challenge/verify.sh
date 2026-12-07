#!/usr/bin/env bash
# Grades the invsync tool in work/. Everything runs on a temporary copy:
#   1. gofmt, go vet, go test -race (your own tests, if any)
#   2. invsync is built, and a checker program (written below) runs a fake inventory API on
#      127.0.0.1 with scripted failures, runs invsync against it in several scenarios, and
#      checks the output file, what is left on disk, request counts and timing, headers,
#      idempotency keys and exit codes.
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
go build -o "$T/invsync" . >"$T/.out" 2>&1 || { show "$T/.out"; fail "go build -o invsync . failed (the main package must be at the root of work/)."; }

mkdir -p "$T/checker"
cat > "$T/checker/main.go" <<'GO'
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"time"
)

var invsync, dir string

const token = "s3cret-token"

func failf(format string, a ...any) {
	fmt.Fprintf(os.Stderr, format+"\n", a...)
	os.Exit(1)
}

type host struct {
	ID     string `json:"id"`
	Name   string `json:"name"`
	Region string `json:"region"`
	Decom  bool   `json:"decommissioned"`
}

// Page tokens deliberately contain characters that must be escaped in a query string.
var tokens = []string{"", "p2 +&/=?#", "p3%zz~;"}

func pageOf(tok string) int {
	for i, t := range tokens {
		if t == tok {
			return i
		}
	}
	return -1
}

func allHosts() []host {
	var hs []host
	regions := []string{"eu-west", "us-east", "ap-south"}
	for i := 30; i >= 1; i-- { // the API returns them in no particular order
		hs = append(hs, host{fmt.Sprintf("h-%03d", i), fmt.Sprintf("node-%d", i), regions[i%3], i == 4 || i == 17 || i == 30})
	}
	return hs
}

// plan says what the fake API does with attempt n (1-based) of a request.
// what is "page0", "page1", "page2" or "post".
type plan func(what string, n int) string

type api struct {
	mu       sync.Mutex
	plan     plan
	nextOf   map[int]string // page index -> next token (to build a loop)
	hits     map[string][]time.Time
	badAuth  int
	postKeys []string
	postCT   []string
	reports  map[string]int
	srv      *http.Server
	url      string
}

func newAPI(p plan) *api {
	a := &api{plan: p, hits: map[string][]time.Time{}, reports: map[string]int{},
		nextOf: map[int]string{0: tokens[1], 1: tokens[2], 2: ""}}
	mux := http.NewServeMux()
	mux.HandleFunc("/inventory/v1/hosts", a.hosts)
	mux.HandleFunc("/inventory/v1/sync-reports", a.report)
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		fmt.Fprintln(os.Stderr, "cannot listen:", err)
		os.Exit(2)
	}
	a.srv = &http.Server{Handler: mux}
	go a.srv.Serve(ln)
	a.url = "http://" + ln.Addr().String() + "/inventory"
	return a
}

func (a *api) record(what string, r *http.Request) (int, bool) {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.hits[what] = append(a.hits[what], time.Now())
	if r.Header.Get("Authorization") != "Bearer "+token {
		a.badAuth++
		return len(a.hits[what]), false
	}
	return len(a.hits[what]), true
}

func (a *api) act(w http.ResponseWriter, r *http.Request, action string) bool {
	switch action {
	case "ok":
		return false
	case "hang":
		select {
		case <-r.Context().Done():
		case <-time.After(4 * time.Second):
		}
		http.Error(w, "too late", http.StatusGatewayTimeout)
	case "429":
		w.Header().Set("Retry-After", "1")
		http.Error(w, `{"error":"rate limited"}`, http.StatusTooManyRequests)
	case "503":
		http.Error(w, `{"error":"unavailable"}`, http.StatusServiceUnavailable)
	case "502":
		http.Error(w, "bad gateway", http.StatusBadGateway)
	case "404":
		http.Error(w, `{"error":"not found"}`, http.StatusNotFound)
	}
	return true
}

func (a *api) hosts(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "method", http.StatusMethodNotAllowed)
		return
	}
	tok := r.URL.Query().Get("page_token")
	_, hasTok := r.URL.Query()["page_token"]
	idx := pageOf(tok)
	if idx < 0 || (idx == 0 && hasTok) {
		a.record("bad-token", r)
		http.Error(w, `{"error":"unknown page token"}`, http.StatusBadRequest)
		return
	}
	what := fmt.Sprintf("page%d", idx)
	n, ok := a.record(what, r)
	if !ok {
		http.Error(w, `{"error":"unauthorized"}`, http.StatusUnauthorized)
		return
	}
	if a.act(w, r, a.plan(what, n)) {
		return
	}
	hs := allHosts()[idx*10 : idx*10+10]
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(map[string]any{"hosts": hs, "next_page_token": a.nextOf[idx]})
}

func (a *api) report(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method", http.StatusMethodNotAllowed)
		return
	}
	n, ok := a.record("post", r)
	if !ok {
		http.Error(w, `{"error":"unauthorized"}`, http.StatusUnauthorized)
		return
	}
	var body struct {
		Hosts *int `json:"hosts"`
	}
	b, _ := io.ReadAll(r.Body)
	if err := json.Unmarshal(b, &body); err != nil || body.Hosts == nil {
		http.Error(w, `{"error":"body must be {\"hosts\": N}"}`, http.StatusBadRequest)
		return
	}
	key := r.Header.Get("Idempotency-Key")
	a.mu.Lock()
	a.postKeys = append(a.postKeys, key)
	a.postCT = append(a.postCT, r.Header.Get("Content-Type"))
	if key != "" {
		a.reports[key] = *body.Hosts // the server records it BEFORE it may fail
	} else {
		a.reports[fmt.Sprintf("no-key-%d", n)] = *body.Hosts
	}
	a.mu.Unlock()
	if a.act(w, r, a.plan("post", n)) {
		return
	}
	w.WriteHeader(http.StatusAccepted)
	fmt.Fprintln(w, `{"status":"recorded"}`)
}

func (a *api) count(what string) int {
	a.mu.Lock()
	defer a.mu.Unlock()
	return len(a.hits[what])
}

func (a *api) total() int {
	a.mu.Lock()
	defer a.mu.Unlock()
	n := 0
	for _, v := range a.hits {
		n += len(v)
	}
	return n
}

type result struct {
	stderr  string
	code    int
	elapsed time.Duration
}

func run(env []string, args ...string) result {
	ctx, cancel := context.WithTimeout(context.Background(), 40*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, invsync, args...)
	for _, e := range os.Environ() {
		if !strings.HasPrefix(e, "INVSYNC_") {
			cmd.Env = append(cmd.Env, e)
		}
	}
	cmd.Env = append(cmd.Env, env...)
	var errb bytes.Buffer
	cmd.Stdout, cmd.Stderr = io.Discard, &errb
	start := time.Now()
	err := cmd.Run()
	r := result{stderr: errb.String(), elapsed: time.Since(start)}
	if ctx.Err() != nil {
		failf("invsync %s did not finish within 40s and was killed.", strings.Join(args, " "))
	}
	var ee *exec.ExitError
	if errors.As(err, &ee) {
		r.code = ee.ExitCode()
	} else if err != nil {
		failf("could not run invsync: %v", err)
	}
	return r
}

var auth = []string{"INVSYNC_TOKEN=" + token}

const oldContent = "{\"hosts\": [\"previous run, must survive a failed sync\"]}\n"

// outDir makes a fresh directory holding an existing inventory file.
func outDir(name string) (string, string) {
	d := filepath.Join(dir, name)
	os.MkdirAll(d, 0o755)
	p := filepath.Join(d, "inventory.json")
	os.WriteFile(p, []byte(oldContent), 0o644)
	return d, p
}

func onlyFile(desc, d string) {
	ents, _ := os.ReadDir(d)
	if len(ents) != 1 {
		var names []string
		for _, e := range ents {
			names = append(names, e.Name())
		}
		failf("%s: the output directory should hold only inventory.json, found %v (temporary files left behind?)", desc, names)
	}
}

func unchanged(desc, p string) {
	b, err := os.ReadFile(p)
	if err != nil || string(b) != oldContent {
		failf("%s: the existing inventory file must be left exactly as it was when the sync fails, but it now holds:\n%s", desc, b)
	}
	onlyFile(desc, filepath.Dir(p))
}

func expectFail(desc string, r result) {
	if r.code != 1 {
		failf("%s: exit %d, want 1. stderr:\n%s", desc, r.code, r.stderr)
	}
}

func main() {
	invsync, dir = os.Args[1], os.Args[2]

	var want struct {
		Hosts []map[string]string `json:"hosts"`
	}
	for i := 1; i <= 30; i++ {
		if i == 4 || i == 17 || i == 30 {
			continue
		}
		h := allHosts()[30-i]
		want.Hosts = append(want.Hosts, map[string]string{"id": h.ID, "name": h.Name, "region": h.Region})
	}

	// 1. a bad night that still succeeds
	a := newAPI(func(what string, n int) string {
		switch {
		case what == "page0" && n == 1:
			return "429"
		case what == "page1" && n == 1:
			return "hang"
		case what == "page2" && n == 1:
			return "503"
		case what == "page2" && n == 2:
			return "502"
		case what == "post" && n == 1:
			return "503"
		}
		return "ok"
	})
	d, out := outDir("night")
	desc := "bad night (429 + Retry-After, a hanging page, 503 then 502, a POST that fails after being recorded)"
	r := run(auth, "-api", a.url, "-out", out, "-timeout", "1s")
	if r.code != 0 {
		failf("%s: exit %d, want 0. stderr:\n%s", desc, r.code, r.stderr)
	}
	if a.badAuth > 0 {
		failf("%s: %d request(s) arrived without \"Authorization: Bearer <INVSYNC_TOKEN>\"", desc, a.badAuth)
	}
	if n := a.count("bad-token"); n > 0 {
		failf("%s: %d request(s) sent a page_token the API never issued. Tokens must be passed back exactly (escape them in the query string).", desc, n)
	}
	for what, n := range map[string]int{"page0": 2, "page1": 2, "page2": 3, "post": 2} {
		if got := a.count(what); got != n {
			failf("%s: the API saw %d request(s) for %s, want %d (retry exactly the failed attempts)", desc, got, what, n)
		}
	}
	if gap := a.hits["page0"][1].Sub(a.hits["page0"][0]); gap < 900*time.Millisecond {
		failf("%s: after a 429 with Retry-After: 1, the retry came %v later; wait the full second", desc, gap.Round(time.Millisecond))
	}
	if r.elapsed > 15*time.Second {
		failf("%s: took %v; with -timeout 1s it should take a few seconds", desc, r.elapsed.Round(time.Second))
	}
	var got struct {
		Hosts []map[string]string `json:"hosts"`
	}
	b, _ := os.ReadFile(out)
	if err := json.Unmarshal(b, &got); err != nil {
		failf("%s: %s is not the contract's JSON (%v):\n%s", desc, filepath.Base(out), err, b)
	}
	if !reflect.DeepEqual(got, want) {
		failf("%s: the inventory file is wrong. Want 27 hosts (decommissioned ones left out), only id/name/region, sorted by id. Got:\n%s", desc, b)
	}
	onlyFile(desc, d)
	key := a.postKeys[0]
	if key == "" || a.postKeys[1] != key {
		failf("%s: the report POST attempts carried Idempotency-Key %q; want one non-empty key, identical on every attempt", desc, a.postKeys)
	}
	if len(a.reports) != 1 || a.reports[key] != 27 {
		failf("%s: the API recorded these reports (key -> hosts): %v; want exactly one, with hosts 27", desc, a.reports)
	}
	if !strings.HasPrefix(a.postCT[0], "application/json") {
		failf("%s: the report POST had Content-Type %q, want application/json", desc, a.postCT[0])
	}
	a.srv.Close()

	// 2. a clean run: new idempotency key, file replaced
	a = newAPI(func(string, int) string { return "ok" })
	_, out2 := outDir("clean")
	r = run(auth, "-api", a.url+"/", "-out", out2)
	if r.code != 0 {
		failf("clean run (api URL with a trailing slash): exit %d, want 0. stderr:\n%s", r.code, r.stderr)
	}
	if len(a.postKeys) != 1 || a.postKeys[0] == key || a.postKeys[0] == "" {
		failf("clean run: Idempotency-Key was %q, and %q in the previous run. Each run needs its own new key.", a.postKeys, key)
	}
	a.srv.Close()

	// 3. wrong token: one request, no retries
	a = newAPI(func(string, int) string { return "ok" })
	_, out = outDir("unauthorized")
	r = run([]string{"INVSYNC_TOKEN=wrong"}, "-api", a.url, "-out", out)
	expectFail("wrong token (401)", r)
	if n := a.total(); n != 1 {
		failf("wrong token (401): the API saw %d requests, want 1. A 401 won't succeed on retry.", n)
	}
	unchanged("wrong token (401)", out)
	a.srv.Close()

	// 4. one page fails every time
	a = newAPI(func(what string, n int) string {
		if what == "page1" {
			return "503"
		}
		return "ok"
	})
	_, out = outDir("down")
	desc = "page 2 always 503, -attempts 3"
	r = run(auth, "-api", a.url, "-out", out, "-attempts", "3")
	expectFail(desc, r)
	if n := a.count("page1"); n != 3 {
		failf("%s: page 2 was requested %d times, want 3", desc, n)
	}
	if a.count("post") != 0 {
		failf("%s: a report was POSTed for a failed sync", desc)
	}
	if r.elapsed > 12*time.Second {
		failf("%s: took %v; waits between attempts must stay under 2s", desc, r.elapsed.Round(time.Second))
	}
	unchanged(desc, out)
	a.srv.Close()

	// 5. a 404 is final
	a = newAPI(func(what string, n int) string {
		if what == "page1" {
			return "404"
		}
		return "ok"
	})
	_, out = outDir("notfound")
	r = run(auth, "-api", a.url, "-out", out)
	expectFail("page 2 returns 404", r)
	if n := a.count("page1"); n != 1 {
		failf("page 2 returns 404: it was requested %d times, want 1 (a 404 is final)", n)
	}
	unchanged("page 2 returns 404", out)
	a.srv.Close()

	// 6. a looping page token
	a = newAPI(func(string, int) string { return "ok" })
	a.nextOf[2] = tokens[1]
	_, out = outDir("loop")
	r = run(auth, "-api", a.url, "-out", out)
	expectFail("the API returns an already-seen page token", r)
	if a.count("post") != 0 || a.total() > 4 {
		failf("the API returns an already-seen page token: %d requests were made; stop as soon as a token repeats", a.total())
	}
	unchanged("the API returns an already-seen page token", out)
	a.srv.Close()

	// 7. nothing listening
	ln, _ := net.Listen("tcp", "127.0.0.1:0")
	dead := "http://" + ln.Addr().String()
	ln.Close()
	_, out = outDir("dead")
	r = run(auth, "-api", dead, "-out", out, "-attempts", "2")
	expectFail("an API that isn't listening", r)
	if r.elapsed > 10*time.Second {
		failf("an API that isn't listening, -attempts 2: took %v", r.elapsed.Round(time.Second))
	}
	unchanged("an API that isn't listening", out)

	// 8. usage
	_, out = outDir("usage")
	for _, c := range []struct {
		env  []string
		args []string
		desc string
	}{
		{nil, []string{"-api", dead, "-out", out}, "INVSYNC_TOKEN unset"},
		{[]string{"INVSYNC_TOKEN="}, []string{"-api", dead, "-out", out}, "INVSYNC_TOKEN empty"},
		{auth, []string{"-out", out}, "no -api"},
		{auth, []string{"-api", dead}, "no -out"},
		{auth, []string{"-api", dead, "-out", out, "-attempts", "0"}, "-attempts 0"},
		{auth, []string{"-api", dead, "-out", out, "-timeout", "soon"}, "-timeout soon"},
	} {
		if r = run(c.env, c.args...); r.code != 2 {
			failf("%s: exit %d, want 2 (usage problem)", c.desc, r.code)
		}
	}
	unchanged("usage errors", out)
}
GO
( cd "$T/checker" && go mod init verify/checker >/dev/null 2>&1 && go build -o "$T/checker.bin" . ) >"$T/.out" 2>&1 \
    || { show "$T/.out"; unrunnable "could not build the verify checker."; }

info "running invsync against a fake API (this takes about 30 seconds)"
mkdir -p "$T/data"
"$T/checker.bin" "$T/invsync" "$T/data" 2>"$T/.out"; rc=$?
[ $rc = 2 ] && { show "$T/.out"; unrunnable "the fake API could not start."; }
[ $rc = 0 ] || { show "$T/.out"; fail "invsync does not meet the contract."; }

pass "invsync pages, retries only what is safe, honours Retry-After, writes atomically and reports exactly once."
