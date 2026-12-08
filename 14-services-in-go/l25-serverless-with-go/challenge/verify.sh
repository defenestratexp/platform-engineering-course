#!/usr/bin/env bash
# Grades the push handler in work/ and the cost model in work/cost.json. Offline:
#   1. go build ./cmd/server, gofmt, go vet
#   2. a harness (written below, standard library only) runs a fake downstream API on
#      127.0.0.1 and starts your binary three times with PORT and DOWNSTREAM_URL set. It
#      measures the time from exec to the first 2xx, sends plain Pub/Sub push requests and
#      CloudEvents in binary and structured mode (valid ones and poison ones), duplicate and
#      concurrent deliveries, downstream failures and hangs, counts the TCP connections the
#      downstream sees, and sends SIGTERM with requests in flight. It checks status codes,
#      what reached the downstream, timings and exit codes only.
#   3. work/cost.json is recomputed from pricing.json and traffic.json (1% tolerance).
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt
require_cmd python3

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
export GOTOOLCHAIN=local GOPROXY=off GOFLAGS=

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
show() { sed 's/^/    /' "$1" | head -n 30 >&2; }

info "go build, gofmt, go vet"
(cd "$W" && go build -o "$T/server" ./cmd/server) >"$T/.out" 2>&1 || { show "$T/.out"; fail "work/cmd/server does not build."; }
unformatted=$(cd "$W" && find . -name '*.go' -exec gofmt -l {} + 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')"
(cd "$W" && go vet ./...) >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }

mkdir -p "$T/h"
printf 'module example.com/harness\n\ngo 1.25.0\n' >"$T/h/go.mod"
cat >"$T/h/main.go" <<'GO'
package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

// ---- the fake downstream API ----

type record struct {
	MessageID   string `json:"message_id"`
	OrderID     string `json:"order_id"`
	Kind        string `json:"kind"`
	AmountCents int64  `json:"amount_cents"`
	Flagged     bool   `json:"flagged"`
}

type downstream struct {
	mu         sync.Mutex
	posts      map[string]int      // message id -> POST /records attempts
	recorded   map[string][]record // message id -> successful records
	badKey     []string
	flakySeen  map[string]bool
	modelGets  atomic.Int32
	modelFails atomic.Int32 // fail this many /model requests first
	newConns   atomic.Int32
	total      atomic.Int32
}

func (d *downstream) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	switch r.URL.Path {
	case "/model":
		d.modelGets.Add(1)
		if d.modelFails.Add(-1) >= 0 {
			http.Error(w, "model store unavailable", 500)
			return
		}
		select {
		case <-time.After(2 * time.Second): // a big model: slow to fetch
		case <-r.Context().Done():
			return
		}
		w.Write([]byte(`{"max_refund_cents": 50000}`))
		return
	case "/records":
	default:
		http.NotFound(w, r)
		return
	}
	d.total.Add(1)
	var rec record
	if r.Method != http.MethodPost || json.NewDecoder(r.Body).Decode(&rec) != nil {
		http.Error(w, "bad record", 400)
		return
	}
	d.mu.Lock()
	d.posts[rec.MessageID]++
	if r.Header.Get("Idempotency-Key") != rec.MessageID {
		d.badKey = append(d.badKey, fmt.Sprintf("%q for message %q", r.Header.Get("Idempotency-Key"), rec.MessageID))
	}
	first := !d.flakySeen[rec.OrderID]
	d.flakySeen[rec.OrderID] = true
	d.mu.Unlock()
	sleep := func(t time.Duration) bool {
		select {
		case <-time.After(t):
			return true
		case <-r.Context().Done():
			return false
		}
	}
	o := rec.OrderID
	switch {
	case strings.HasPrefix(o, "fail-"):
		http.Error(w, "unavailable", 503)
		return
	case strings.HasPrefix(o, "flaky-") && first:
		http.Error(w, "unavailable", 503)
		return
	case strings.HasPrefix(o, "slowfail-"):
		sleep(300 * time.Millisecond)
		http.Error(w, "unavailable", 503)
		return
	case strings.HasPrefix(o, "hang-"):
		sleep(60 * time.Second)
		return
	case strings.HasPrefix(o, "slow2s-"):
		if !sleep(2 * time.Second) {
			return
		}
	case strings.HasPrefix(o, "slow-"):
		if !sleep(300 * time.Millisecond) {
			return
		}
	}
	d.mu.Lock()
	d.recorded[rec.MessageID] = append(d.recorded[rec.MessageID], rec)
	d.mu.Unlock()
	w.WriteHeader(201)
}

func (d *downstream) count(id string) (posts, recs int) {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.posts[id], len(d.recorded[id])
}

func (d *downstream) rec(id string) []record {
	d.mu.Lock()
	defer d.mu.Unlock()
	return append([]record{}, d.recorded[id]...)
}

// ---- requests ----

type mode int

const (
	plain mode = iota
	binary
	structured
)

const ceType = "google.cloud.pubsub.topic.v1.messagePublished"
const ceSource = "//pubsub.googleapis.com/projects/example-project/topics/orders"

func payload(order, kind string, cents int64) string {
	b, _ := json.Marshal(map[string]any{"order_id": order, "kind": kind, "amount_cents": cents})
	return base64.StdEncoding.EncodeToString(b)
}

func wrapper(id, data string) map[string]any {
	return map[string]any{
		"message": map[string]any{
			"data": data, "messageId": id, "message_id": id,
			"publishTime": "2026-01-01T00:00:00Z", "attributes": map[string]string{"origin": "checkout"},
		},
		"subscription": "projects/example-project/subscriptions/orders-push",
	}
}

type req struct {
	headers map[string]string
	body    []byte
}

func build(m mode, id, data string) req {
	w, _ := json.Marshal(wrapper(id, data))
	switch m {
	case binary:
		return req{map[string]string{"Content-Type": "application/json", "ce-specversion": "1.0", "ce-id": id,
			"ce-source": ceSource, "ce-type": ceType, "ce-time": "2026-01-01T00:00:00Z"}, w}
	case structured:
		b, _ := json.Marshal(map[string]any{"specversion": "1.0", "id": id, "source": ceSource, "type": ceType,
			"time": "2026-01-01T00:00:00Z", "datacontenttype": "application/json", "data": json.RawMessage(w)})
		return req{map[string]string{"Content-Type": "application/cloudevents+json; charset=utf-8"}, b}
	}
	return req{map[string]string{"Content-Type": "application/json"}, w}
}

func msg(m mode, id, order, kind string, cents int64) req {
	return build(m, id, payload(order, kind, cents))
}

var client = &http.Client{Timeout: 20 * time.Second}

func (s *server) send(method string, r req) (int, time.Duration, error) {
	hr, _ := http.NewRequest(method, s.url, bytes.NewReader(r.body))
	for k, v := range r.headers {
		hr.Header.Set(k, v)
	}
	start := time.Now()
	resp, err := client.Do(hr)
	if err != nil {
		return 0, time.Since(start), err
	}
	io.Copy(io.Discard, resp.Body)
	resp.Body.Close()
	return resp.StatusCode, time.Since(start), nil
}

func (s *server) post(r req) int {
	code, _, err := s.send(http.MethodPost, r)
	if err != nil {
		return 0
	}
	return code
}

// ---- the server under test ----

type server struct {
	cmd    *exec.Cmd
	url    string
	logf   string
	exited chan struct{}
	err    error
}

func freePort() int {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		panic(err)
	}
	defer l.Close()
	return l.Addr().(*net.TCPAddr).Port
}

func start(bin, dsURL, logf string) *server {
	port := freePort()
	cmd := exec.Command(bin)
	cmd.Env = append(os.Environ(), fmt.Sprintf("PORT=%d", port), "DOWNSTREAM_URL="+dsURL)
	lf, _ := os.Create(logf)
	cmd.Stdout, cmd.Stderr = lf, lf
	s := &server{cmd: cmd, url: fmt.Sprintf("http://127.0.0.1:%d/", port), logf: logf, exited: make(chan struct{})}
	if err := cmd.Start(); err != nil {
		fatal("cannot start the server binary: %v", err)
	}
	go func() { s.err = cmd.Wait(); lf.Close(); close(s.exited) }()
	return s
}

func (s *server) kill() {
	s.cmd.Process.Kill()
	<-s.exited
}

var current *server

func fatal(format string, a ...any) {
	fmt.Fprintf(os.Stderr, "FAIL: "+format+"\n", a...)
	if current != nil {
		select {
		case <-current.exited:
		default:
			current.cmd.Process.Kill()
		}
		if b, err := os.ReadFile(current.logf); err == nil && len(b) > 0 {
			lines := strings.Split(strings.TrimSpace(string(b)), "\n")
			if len(lines) > 8 {
				lines = lines[len(lines)-8:]
			}
			fmt.Fprintf(os.Stderr, "  last lines of your server's output:\n    %s\n", strings.Join(lines, "\n    "))
		}
	}
	os.Exit(1)
}

func step(s string) { fmt.Println("  " + s) }

func main() {
	bin, tmp := os.Args[1], os.Args[2]
	ds := &downstream{posts: map[string]int{}, recorded: map[string][]record{}, flakySeen: map[string]bool{}}
	dl, _ := net.Listen("tcp", "127.0.0.1:0")
	dsrv := &http.Server{Handler: ds, ConnState: func(c net.Conn, st http.ConnState) {
		if st == http.StateNew {
			ds.newConns.Add(1)
		}
	}}
	go dsrv.Serve(dl)
	dsURL := "http://" + dl.Addr().String()
	ds.modelFails.Store(1)

	// 1. cold start
	step("cold start: exec to first 2xx")
	s := start(bin, dsURL, tmp+"/run1.log")
	current = s
	t0 := time.Now()
	first := msg(plain, "m-cold", "o-cold", "payment", 1200)
	var got int
	for time.Since(t0) < 8*time.Second {
		select {
		case <-s.exited:
			fatal("the server exited during start-up (%v). It must listen on $PORT (here %s) and run with DOWNSTREAM_URL set", s.err, s.url)
		default:
		}
		if got = s.post(first); got/100 == 2 {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	ttf := time.Since(t0)
	if got/100 != 2 {
		fatal("no 2xx for a valid payment message within 8s of starting (last status %d). Does it listen on $PORT?", got)
	}
	if ttf > time.Second {
		fatal("the first 2xx came %v after exec; the budget is 1s. Something slow runs before the server can answer (the fraud model is only needed for refunds)", ttf.Round(time.Millisecond))
	}
	if n := ds.modelGets.Load(); n != 0 {
		fatal("the fraud model was fetched %d time(s) before any refund arrived; load it on first use", n)
	}
	step(fmt.Sprintf("first 2xx after %v", ttf.Round(time.Millisecond)))
	if p, r := ds.count("m-cold"); r != 1 {
		fatal("after a 2xx for message m-cold the downstream holds %d record(s) for it (%d attempt(s)). Acknowledge only after the record is written", r, p)
	}

	// 2. formats and fields
	step("plain push, binary CloudEvent, structured CloudEvent")
	for i, m := range []mode{plain, binary, structured} {
		id := fmt.Sprintf("m-fmt-%d", i)
		if c := s.post(msg(m, id, fmt.Sprintf("o-fmt-%d", i), "payment", int64(100+i))); c/100 != 2 {
			fatal("a valid %s request got %d; want 2xx", []string{"plain Pub/Sub push", "binary-mode CloudEvent", "structured-mode CloudEvent"}[m], c)
		}
		r := ds.rec(id)
		if len(r) != 1 || r[0].OrderID != fmt.Sprintf("o-fmt-%d", i) || r[0].Kind != "payment" || r[0].AmountCents != int64(100+i) || r[0].Flagged {
			fatal("record for %s: %+v; want one record with the order's id, kind, amount and flagged false", id, r)
		}
	}
	ds.mu.Lock()
	bad := append([]string{}, ds.badKey...)
	ds.mu.Unlock()
	if len(bad) > 0 {
		fatal("records must carry the header Idempotency-Key: <message ID>; got %s", bad[0])
	}

	step("poison messages: 400, nothing recorded")
	before := ds.total.Load()
	poison := map[string]req{}
	setH := func(r req, k, v string) req {
		h := map[string]string{}
		for a, b := range r.headers {
			h[a] = b
		}
		if v == "" {
			delete(h, k)
		} else {
			h[k] = v
		}
		r.headers = h
		return r
	}
	good := msg(binary, "p-1", "o-p", "payment", 100)
	poison["CloudEvent specversion 0.3"] = setH(good, "ce-specversion", "0.3")
	poison["CloudEvent without ce-id"] = setH(good, "ce-id", "")
	poison["CloudEvent without ce-source"] = setH(good, "ce-source", "")
	poison["CloudEvent of type google.cloud.storage.object.v1.finalized"] = setH(good, "ce-type", "google.cloud.storage.object.v1.finalized")
	st := msg(structured, "p-2", "o-p", "payment", 100)
	var ce map[string]any
	json.Unmarshal(st.body, &ce)
	delete(ce, "specversion")
	st.body, _ = json.Marshal(ce)
	poison["structured CloudEvent without specversion"] = st
	poison["structured CloudEvent that isn't JSON"] = req{map[string]string{"Content-Type": "application/cloudevents+json"}, []byte(`{"specversion":`)}
	poison["a body that isn't JSON"] = req{map[string]string{"Content-Type": "application/json"}, []byte("hello")}
	poison["a wrapper with no message"] = req{map[string]string{"Content-Type": "application/json"}, []byte(`{"subscription":"projects/p/subscriptions/s"}`)}
	poison["message data that isn't base64"] = build(plain, "p-3", "%%%not-base64")
	poison["message data that isn't JSON"] = build(plain, "p-4", base64.StdEncoding.EncodeToString([]byte("not json")))
	poison["a message without messageId"] = build(plain, "", payload("o-p", "payment", 100))
	poison["an event without order_id"] = msg(plain, "p-5", "", "payment", 100)
	poison["an event with amount_cents 0"] = msg(plain, "p-6", "o-p", "payment", 0)
	poison["an event with amount_cents -5"] = msg(plain, "p-7", "o-p", "refund", -5)
	poison["an event of kind chargeback"] = msg(plain, "p-8", "o-p", "chargeback", 100)
	for name, r := range poison {
		if c := s.post(r); c != 400 {
			fatal("%s got %d; want 400. A message that can never succeed is poison: answer 400 at once, never 2xx (it would be lost) and never 5xx (it looks like an outage)", name, c)
		}
	}
	if after := ds.total.Load(); after != before {
		fatal("poison messages reached the downstream (%d record request(s))", after-before)
	}
	if c, _, _ := s.send(http.MethodGet, req{}); c != 405 {
		fatal("GET / got %d; want 405", c)
	}

	// 3. dedup and transient failures
	step("duplicates, transient failures, redelivery")
	r1 := msg(plain, "m-dup", "o-dup", "payment", 700)
	for i := range 3 {
		if c := s.post(r1); c/100 != 2 {
			fatal("delivery %d of message m-dup got %d; want 2xx", i+1, c)
		}
	}
	if p, _ := ds.count("m-dup"); p != 1 {
		fatal("3 deliveries of one message ID made %d record request(s); want 1 (deduplicate by message ID)", p)
	}
	if c := s.post(msg(binary, "m-dup-2", "o-dup", "payment", 700)); c/100 != 2 {
		fatal("a new message ID for the same order got %d", c)
	}
	if _, r := ds.count("m-dup-2"); r != 1 {
		fatal("a second message for the same order was not recorded: deduplicate by message ID, not by order")
	}
	if c := s.post(msg(plain, "m-fail", "fail-1", "payment", 5)); c < 500 || c > 599 {
		fatal("the downstream answered 503: got %d; want 5xx so Pub/Sub redelivers", c)
	}
	fl := msg(plain, "m-flaky", "flaky-1", "payment", 5)
	if c := s.post(fl); c < 500 || c > 599 {
		fatal("the downstream failed the first attempt: got %d; want 5xx", c)
	}
	if c := s.post(fl); c/100 != 2 {
		fatal("the redelivery after a failure got %d; want 2xx. A failed message must not be remembered as done", c)
	}
	if p, r := ds.count("m-flaky"); p != 2 || r != 1 {
		fatal("message m-flaky: %d attempts, %d records; want 2 and 1", p, r)
	}

	step("concurrent deliveries of one message")
	var wg sync.WaitGroup
	codes := make([]int, 10)
	for i := range codes {
		wg.Add(1)
		go func() { defer wg.Done(); codes[i] = s.post(msg(binary, "m-conc", "slow-1", "payment", 9)) }()
	}
	wg.Wait()
	ok2 := 0
	for _, c := range codes {
		if c/100 == 2 {
			ok2++
		} else if c/100 == 4 {
			fatal("10 concurrent deliveries of one message: one got %d. A duplicate is not poison; codes were %v", c, codes)
		}
	}
	if p, _ := ds.count("m-conc"); p != 1 || ok2 == 0 {
		fatal("10 concurrent deliveries of one message: %d record request(s), codes %v; want exactly 1 request and at least one 2xx", p, codes)
	}
	codes = make([]int, 5)
	for i := range codes {
		wg.Add(1)
		go func() { defer wg.Done(); codes[i] = s.post(msg(plain, "m-conc-fail", "slowfail-1", "payment", 9)) }()
	}
	wg.Wait()
	for _, c := range codes {
		if c/100 == 2 {
			fatal("5 concurrent deliveries of a message whose record fails: codes %v. A delivery acked while another copy was still being processed, and that processing failed: the message is lost", codes)
		}
	}

	// 4. connection reuse
	step("one HTTP client for the instance")
	conns := ds.newConns.Load()
	for i := range 30 {
		if c := s.post(msg(plain, fmt.Sprintf("m-seq-%d", i), fmt.Sprintf("o-seq-%d", i), "payment", 10)); c/100 != 2 {
			fatal("sequential message %d got %d", i, c)
		}
	}
	if n := ds.newConns.Load() - conns; n > 2 {
		fatal("30 sequential messages opened %d new connections to the downstream; want at most 2. Create one http.Client at start-up and reuse it (and read response bodies to the end so connections go back to the pool)", n)
	}

	// 5. the lazily loaded model
	step("the fraud model: loaded on first use, once, retried after a failure")
	if c := s.post(msg(plain, "m-ref-0", "o-ref-0", "refund", 100)); c < 500 || c > 599 {
		fatal("a refund while the model can't be loaded (the model API answered 500): got %d; want 5xx", c)
	}
	codes = make([]int, 5)
	for i := range codes {
		wg.Add(1)
		go func() {
			defer wg.Done()
			codes[i] = s.post(msg(binary, fmt.Sprintf("m-ref-%d", i+1), fmt.Sprintf("o-ref-%d", i+1), "refund", int64(30000+i*10000)))
		}()
	}
	wg.Wait()
	for i, c := range codes {
		if c/100 != 2 {
			fatal("5 concurrent refunds after the model API recovered: codes %v; want all 2xx. A failed load must be retried, not remembered", codes)
		}
		r := ds.rec(fmt.Sprintf("m-ref-%d", i+1))
		want := 30000+i*10000 > 50000
		if len(r) != 1 || r[0].Flagged != want || r[0].Kind != "refund" {
			fatal("refund of %d with max_refund_cents 50000: record %+v; want flagged %v", 30000+i*10000, r, want)
		}
	}
	for i := range 3 {
		s.post(msg(plain, fmt.Sprintf("m-ref-x%d", i), "o-ref-x", "refund", 5))
	}
	if n := ds.modelGets.Load(); n != 2 {
		fatal("the model API was called %d times (one failed load, 5 concurrent refunds, then 3 more); want exactly 2: the failed one and one successful load shared by everyone after it", n)
	}

	// 6. a downstream that hangs
	step("a downstream that never answers")
	code, took, err := s.send(http.MethodPost, msg(plain, "m-hang", "hang-1", "payment", 3))
	if err != nil || code < 500 || code > 599 || took > 7*time.Second {
		fatal("a record request that never gets an answer: status %d, error %v, after %v; want a 5xx within 7s (give downstream calls a deadline of at most 5s)", code, err, took.Round(time.Millisecond))
	}
	s.kill()

	// 7. graceful shutdown
	step("SIGTERM with a request in flight")
	s = start(bin, dsURL, tmp+"/run2.log")
	current = s
	waitUp(s, "m-up-2")
	type res struct {
		code int
		err  error
	}
	done := make(chan res, 1)
	go func() {
		c, _, err := s.send(http.MethodPost, msg(plain, "m-drain", "slow2s-1", "payment", 4))
		done <- res{c, err}
	}()
	time.Sleep(300 * time.Millisecond)
	s.cmd.Process.Signal(syscall.SIGTERM)
	t1 := time.Now()
	r := <-done
	if r.err != nil || r.code/100 != 2 {
		fatal("a request in flight when SIGTERM arrived (its record takes 2s) ended with status %d, error %v; want 2xx. Stop accepting, finish in-flight requests, then exit", r.code, r.err)
	}
	select {
	case <-s.exited:
	case <-time.After(10 * time.Second):
		fatal("the server was still running 10s after SIGTERM; Cloud Run sends SIGKILL after 10s")
	}
	if s.err != nil {
		fatal("after a clean drain the server exited with %v; want exit status 0", s.err)
	}
	step(fmt.Sprintf("drained and exited 0, %v after SIGTERM", time.Since(t1).Round(time.Millisecond)))

	step("SIGTERM with a request stuck on a hanging downstream")
	s = start(bin, dsURL, tmp+"/run3.log")
	current = s
	waitUp(s, "m-up-3")
	go s.send(http.MethodPost, msg(plain, "m-hang-2", "hang-2", "payment", 4))
	time.Sleep(300 * time.Millisecond)
	s.cmd.Process.Signal(syscall.SIGTERM)
	select {
	case <-s.exited:
	case <-time.After(10 * time.Second):
		fatal("with a request stuck on a hanging downstream, the server was still running 10s after SIGTERM; want it to exit within 10s")
	}
	if s.err != nil {
		fatal("after SIGTERM with a stuck request the server exited with %v; want 0 (the request's own deadline ends it within the drain window)", s.err)
	}
	current = nil
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	dsrv.Shutdown(ctx)
	fmt.Println("OK")
}

func waitUp(s *server, id string) {
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		if s.post(msg(plain, id, "o-"+id, "payment", 1))/100 == 2 {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	fatal("the server did not answer 2xx within 5s of starting")
}

GO
(cd "$T/h" && go build -o "$T/harness" .) >"$T/.out" 2>&1 || { show "$T/.out"; unrunnable "the grading harness did not build (a broken verify.sh, not your code)."; }

info "running your server against a fake downstream (about 25 seconds)"
"$T/harness" "$T/server" "$T" || fail "the push handler does not meet the contract (above)."

info "cost model"
[ -f "$W/cost.json" ] || fail "work/cost.json is missing. Run ./setup.sh or copy starter/cost.json."
python3 - "$DRILL_DIR/pricing.json" "$DRILL_DIR/traffic.json" "$W/cost.json" <<'PY' || exit 1
import json, math, sys
p, t = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
try:
    a = json.load(open(sys.argv[3]))
except ValueError as e:
    print(f"FAIL: work/cost.json is not valid JSON: {e}", file=sys.stderr); sys.exit(1)
n, d = t["messages_per_month"], t["handler_duration_ms"]
f, ao, ps = p["faas"], p["always_on"], p["pubsub"]
billed = math.ceil(d / f["billing_granularity_ms"]) * f["billing_granularity_ms"]
req = n * f["price_per_million_requests_usd"] / 1e6
faas = req + n * billed / 1000 * t["faas"]["memory_gb"] * f["price_per_gb_second_usd"]
faas_ms = req + n * d / 1000 * t["faas"]["memory_gb"] * f["price_per_gb_second_usd"]
x = t["always_on"]
inst = math.ceil(x["peak_messages_per_second"] * d / 1000 / x["max_concurrent_requests_per_instance"])
always = inst * t["seconds_per_month"] * (x["vcpu"] * ao["price_per_vcpu_second_usd"] + x["memory_gib"] * ao["price_per_gib_second_usd"])
want = {
    "faas_billed_ms_per_request": billed,
    "faas_monthly_usd": faas,
    "faas_monthly_usd_if_billed_per_ms": faas_ms,
    "instances_needed": inst,
    "always_on_monthly_usd": always,
    "cheaper": "faas" if faas < always else "always_on",
    "break_even_messages_per_month": always / (faas / n),
    "pubsub_monthly_usd": n * max(t["message_size_bytes"], ps["min_billable_bytes_per_message"]) * (1 + t["subscriptions"]) / 2**40 * ps["price_per_tib_usd"],
}
wrong = []
for k, v in want.items():
    g = a.get(k)
    if g is None:
        wrong.append(f"{k} is missing or null")
    elif isinstance(v, str):
        if g != v:
            wrong.append(f"{k} is {g!r}")
    elif isinstance(v, int):
        if not isinstance(g, (int, float)) or g != v:
            wrong.append(f"{k} is {g} (an exact whole number is expected)")
    elif not isinstance(g, (int, float)) or abs(g - v) > 0.01 * abs(v):
        wrong.append(f"{k} is {g} (more than 1% off)")
if wrong:
    print("FAIL: work/cost.json: " + "; ".join(wrong) + ". The formulas are in the challenge README.", file=sys.stderr)
    sys.exit(1)
PY

pass "the handler validates the envelope, acks only what it recorded, dead-letters poison, dedups, starts fast, reuses its client and drains on SIGTERM; the cost model adds up."
