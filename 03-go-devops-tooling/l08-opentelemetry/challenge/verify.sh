#!/usr/bin/env bash
# Grades the instrumented shop in work/. Everything runs on a temporary copy, offline:
#   1. gofmt, go vet, go test -race (your own tests, if any), with the vendored modules
#   2. both services are built and started with their telemetry going to files (the
#      OpenTelemetry stdout exporters' JSON). A checker program (written below) sends
#      requests with known W3C traceparent headers, stops both services with SIGTERM, then
#      reads the files and checks span names, kinds, parent/child links across the HTTP
#      hop, attributes, status, events, sampling, and the request counter.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
[ -d "$W/vendor" ] || fail "work/vendor is missing. Copy it back from starter/vendor (the grade runs offline)."
export GOTOOLCHAIN=local GOPROXY=off GOFLAGS=-mod=vendor

T=$(mktemp -d)
cleanup() {
    pkill -KILL -f "$T/bin/" 2>/dev/null
    rm -rf "$T"
}
trap cleanup EXIT
mkdir -p "$T/src" "$T/bin" && cp -R "$W/." "$T/src/"
cd "$T/src"
show() { sed 's/^/    /' "$1" | head -n 30 >&2; }

info "gofmt, go vet, go test -race"
unformatted=$(find . -name '*.go' -not -path './vendor/*' -exec gofmt -l {} + 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }
race=-race
cc=$(go env CC); cc=${cc%% *}
if [ "$(go env CGO_ENABLED)" != 1 ] || ! command -v "${cc:-gcc}" >/dev/null 2>&1; then
    race=""; info "race detector unavailable (it needs cgo and a C compiler); testing without -race"
fi
go test $race -count=1 ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go test fails."; }
for svc in frontend inventory; do
    go build -o "$T/bin/$svc" "./cmd/$svc" >"$T/.out" 2>&1 || { show "$T/.out"; fail "go build ./cmd/$svc failed."; }
done

mkdir -p "$T/checker"
cat > "$T/checker/main.go" <<'GO'
package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"strings"
	"syscall"
	"time"
)

var procs []*exec.Cmd

func failf(format string, a ...any) {
	for _, p := range procs {
		if p.Process != nil {
			p.Process.Kill()
		}
	}
	fmt.Fprintf(os.Stderr, format+"\n", a...)
	os.Exit(1)
}

func freePort() string {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		fmt.Fprintln(os.Stderr, "cannot listen:", err)
		os.Exit(2)
	}
	defer l.Close()
	return l.Addr().String()
}

type spanCtx struct {
	TraceID string
	SpanID  string
	Remote  bool
}

type kv struct {
	Key   string
	Value struct {
		Type  string
		Value any
	}
}

type span struct {
	Name        string
	SpanContext spanCtx
	Parent      spanCtx
	SpanKind    int
	Attributes  []kv
	Events      []struct{ Name string }
	Status      struct{ Code, Description string }
	Resource    []kv
}

func (s span) attr(k string) (kv, bool) {
	for _, a := range s.Attributes {
		if a.Key == k {
			return a, true
		}
	}
	return kv{}, false
}

func (s span) service() string {
	for _, a := range s.Resource {
		if a.Key == "service.name" {
			v, _ := a.Value.Value.(string)
			return v
		}
	}
	return ""
}

func (s span) String() string {
	return fmt.Sprintf("%q (kind %d, trace %s, span %s, parent %s)", s.Name, s.SpanKind, s.SpanContext.TraceID, s.SpanContext.SpanID, s.Parent.SpanID)
}

func decodeAll(path string, each func(json.RawMessage)) {
	b, err := os.ReadFile(path)
	if err != nil {
		failf("cannot read %s: %v. Write the telemetry to the file named in the environment variable.", path, err)
	}
	dec := json.NewDecoder(bytes.NewReader(b))
	for {
		var raw json.RawMessage
		if err := dec.Decode(&raw); err == io.EOF {
			return
		} else if err != nil {
			failf("%s is not a stream of JSON objects (%v); use the OpenTelemetry stdout exporters", path, err)
		}
		each(raw)
	}
}

func spans(path string) []span {
	var out []span
	decodeAll(path, func(raw json.RawMessage) {
		var s span
		if json.Unmarshal(raw, &s) == nil && s.SpanContext.SpanID != "" {
			out = append(out, s)
		}
	})
	return out
}

// counter returns the latest value per "outcome" attribute of a monotonic sum.
func counter(path, name string) (map[string]float64, bool) {
	vals := map[string]float64{}
	found, mono := false, true
	decodeAll(path, func(raw json.RawMessage) {
		var rec struct {
			ScopeMetrics []struct {
				Metrics []struct {
					Name string
					Data struct {
						DataPoints []struct {
							Attributes []kv
							Value      float64
						}
						IsMonotonic *bool
					}
				}
			}
		}
		if json.Unmarshal(raw, &rec) != nil {
			return
		}
		for _, sm := range rec.ScopeMetrics {
			for _, m := range sm.Metrics {
				if m.Name != name {
					continue
				}
				found = true
				if m.Data.IsMonotonic == nil || !*m.Data.IsMonotonic {
					mono = false
				}
				for _, dp := range m.Data.DataPoints {
					o := ""
					for _, a := range dp.Attributes {
						if a.Key == "outcome" {
							o, _ = a.Value.Value.(string)
						}
					}
					if dp.Value > vals[o] {
						vals[o] = dp.Value
					}
				}
			}
		}
	})
	if !found {
		return nil, false
	}
	if !mono {
		failf("%s is not a monotonic counter; use an Int64Counter (or Float64Counter)", name)
	}
	return vals, true
}

func start(bin string, env []string, args ...string) *exec.Cmd {
	c := exec.Command(bin, args...)
	c.Env = append(os.Environ(), env...)
	var errb bytes.Buffer
	c.Stdout, c.Stderr = io.Discard, &errb
	if err := c.Start(); err != nil {
		failf("cannot start %s: %v", bin, err)
	}
	procs = append(procs, c)
	return c
}

func waitPort(addr, name string) {
	deadline := time.Now().Add(10 * time.Second)
	for time.Now().Before(deadline) {
		if c, err := net.DialTimeout("tcp", addr, 200*time.Millisecond); err == nil {
			c.Close()
			return
		}
		time.Sleep(100 * time.Millisecond)
	}
	failf("%s is not listening on %s after 10s", name, addr)
}

func stop(c *exec.Cmd, name string) {
	c.Process.Signal(syscall.SIGTERM)
	done := make(chan error, 1)
	go func() { done <- c.Wait() }()
	select {
	case <-done:
	case <-time.After(10 * time.Second):
		failf("%s did not exit within 10s of SIGTERM", name)
	}
}

const (
	t1 = "6f1d2c3b4a5968778695a4b3c2d1e0f1"
	t2 = "0af7651916cd43dd8448eb211c80319c"
	t3 = "4bf92f3577b34da6a3ce929d0e0e4736"
	t4 = "11112222333344445555666677778888"
	t5 = "a3ce929d0e0e47364bf92f3577b34da6"
	p1 = "b7ad6b7169203331"
	p2 = "00f067aa0ba902b7"
	p3 = "53995c3f42cd8ad8"
	p4 = "1234567812345678"
	p5 = "e457b5a2e4d86bd1"
)

func main() {
	feBin, invBin, dir := os.Args[1], os.Args[2], os.Args[3]
	feAddr, invAddr := freePort(), freePort()
	ft, fm, it, im := dir+"/frontend-traces.json", dir+"/frontend-metrics.json", dir+"/inventory-traces.json", dir+"/inventory-metrics.json"

	inv := start(invBin, []string{"SHOP_TRACES_FILE=" + it, "SHOP_METRICS_FILE=" + im}, "-addr", invAddr)
	fe := start(feBin, []string{"SHOP_TRACES_FILE=" + ft, "SHOP_METRICS_FILE=" + fm}, "-addr", feAddr, "-inventory", "http://"+invAddr)
	waitPort(invAddr, "inventory")
	waitPort(feAddr, "frontend")

	client := &http.Client{Timeout: 10 * time.Second}
	send := func(sku string, qty int, traceparent string, want int) {
		req, _ := http.NewRequest(http.MethodGet, fmt.Sprintf("http://%s/checkout?sku=%s&qty=%d", feAddr, sku, qty), nil)
		if traceparent != "" {
			req.Header.Set("traceparent", traceparent)
		}
		resp, err := client.Do(req)
		if err != nil {
			failf("GET /checkout?sku=%s&qty=%d: %v", sku, qty, err)
		}
		io.Copy(io.Discard, resp.Body)
		resp.Body.Close()
		if resp.StatusCode != want {
			failf("GET /checkout?sku=%s&qty=%d returned %d, want %d. The shop's behaviour must not change.", sku, qty, resp.StatusCode, want)
		}
	}
	send("ABC-123", 2, "00-"+t1+"-"+p1+"-01", 200)
	send("ABC-123", 1, "00-"+t2+"-"+p2+"-01", 200)
	send("ABC-123", 500, "00-"+t3+"-"+p3+"-01", 409)
	send("ABC-123", 1, "00-"+t4+"-"+p4+"-00", 200) // not sampled
	send("ABC-123", 3, "", 200)                   // no incoming trace: a new root
	send("XYZ-999", 1, "00-"+t5+"-"+p5+"-01", 200)

	stop(fe, "frontend")
	stop(inv, "inventory")

	fs, is := spans(ft), spans(it)
	if len(fs) == 0 {
		failf("the frontend recorded no spans in %s. Is a tracer provider installed, and is it shut down (flushed) on exit?", ft)
	}
	if len(is) == 0 {
		failf("the inventory recorded no spans in %s. Is a tracer provider installed, and is it shut down (flushed) on exit?", it)
	}
	for _, s := range fs {
		if s.service() != "frontend" {
			failf("frontend span %s has service.name %q in its resource, want \"frontend\"", s, s.service())
		}
	}
	for _, s := range is {
		if s.service() != "inventory" {
			failf("inventory span %s has service.name %q in its resource, want \"inventory\"", s, s.service())
		}
	}
	inTrace := func(all []span, trace string) []span {
		var out []span
		for _, s := range all {
			if s.SpanContext.TraceID == trace {
				out = append(out, s)
			}
		}
		return out
	}
	find := func(all []span, desc string, ok func(span) bool) span {
		var hit []span
		for _, s := range all {
			if ok(s) {
				hit = append(hit, s)
			}
		}
		if len(hit) != 1 {
			var names []string
			for _, s := range all {
				names = append(names, s.String())
			}
			failf("want exactly one %s, found %d. Spans in this trace:\n    %s", desc, len(hit), strings.Join(names, "\n    "))
		}
		return hit[0]
	}
	attrIs := func(s span, key, typ string, want any) {
		a, ok := s.attr(key)
		if !ok {
			failf("span %s has no %q attribute", s, key)
		}
		got := a.Value.Value
		if f, isF := got.(float64); isF {
			got = int(f)
		}
		if a.Value.Type != typ || got != want {
			failf("span %s: attribute %s is %v (%s), want %v (%s)", s, key, a.Value.Value, a.Value.Type, want, typ)
		}
	}

	// checkChain verifies one request's trace across both services and returns the
	// reserve-stock span.
	checkChain := func(label, trace, parent, sku string, qty int) span {
		f := inTrace(fs, trace)
		if len(f) == 0 {
			failf("[%s] the frontend has no spans in trace %s, the trace ID from the request's traceparent. Is the W3C TraceContext propagator set, and does the server extract it?", label, trace)
		}
		srv := find(f, fmt.Sprintf("[%s] frontend server span named \"GET /checkout\" (SpanKind 2)", label), func(s span) bool { return s.Name == "GET /checkout" && s.SpanKind == 2 })
		if parent != "" && srv.Parent.SpanID != parent {
			failf("[%s] the frontend server span's parent is %q, want %q (the span ID in the incoming traceparent)", label, srv.Parent.SpanID, parent)
		}
		if parent == "" && strings.Trim(srv.Parent.SpanID, "0") != "" {
			failf("[%s] a request with no traceparent must start a new root span, but the server span has parent %q", label, srv.Parent.SpanID)
		}
		rs := find(f, fmt.Sprintf("[%s] span named \"reserve-stock\" (SpanKind 1, internal) whose parent is the server span", label), func(s span) bool {
			return s.Name == "reserve-stock" && s.SpanKind == 1 && s.Parent.SpanID == srv.SpanContext.SpanID
		})
		attrIs(rs, "shop.sku", "STRING", sku)
		attrIs(rs, "shop.quantity", "INT64", qty)
		cl := find(f, fmt.Sprintf("[%s] client span (SpanKind 3) whose parent is reserve-stock (the HTTP call to the inventory)", label), func(s span) bool {
			return s.SpanKind == 3 && s.Parent.SpanID == rs.SpanContext.SpanID
		})
		iv := inTrace(is, trace)
		if len(iv) == 0 {
			failf("[%s] the inventory has no spans in trace %s: the trace context did not cross the HTTP call. Does the client's transport inject it, with the request's context?", label, trace)
		}
		isrv := find(iv, fmt.Sprintf("[%s] inventory server span named \"POST /reserve\" (SpanKind 2)", label), func(s span) bool { return s.Name == "POST /reserve" && s.SpanKind == 2 })
		if isrv.Parent.SpanID != cl.SpanContext.SpanID {
			failf("[%s] the inventory server span's parent is %q, want %q (the frontend's client span)", label, isrv.Parent.SpanID, cl.SpanContext.SpanID)
		}
		attrIs(isrv, "shop.sku", "STRING", sku)
		return rs
	}

	rs := checkChain("ok", t1, p1, "ABC-123", 2)
	if rs.Status.Code == "Error" {
		failf("[ok] reserve-stock has status Error for a successful reservation")
	}
	checkChain("ok-2", t2, p2, "ABC-123", 1)
	checkChain("ok-3", t5, p5, "XYZ-999", 1)
	rs = checkChain("out-of-stock", t3, p3, "ABC-123", 500)
	if rs.Status.Code != "Error" {
		failf("[out-of-stock] reserve-stock has status %q, want Error", rs.Status.Code)
	}
	hasEvent := false
	for _, e := range rs.Events {
		hasEvent = hasEvent || e.Name == "out_of_stock"
	}
	if !hasEvent {
		failf("[out-of-stock] reserve-stock has no event named \"out_of_stock\"")
	}

	if n := len(inTrace(fs, t4)) + len(inTrace(is, t4)); n > 0 {
		failf("[not sampled] the request whose traceparent has flags 00 (not sampled) produced %d spans; a parent-based sampler must honour the caller's decision, in both services", n)
	}

	// the request without a traceparent: find its reserve-stock by quantity
	var root span
	for _, s := range fs {
		if a, ok := s.attr("shop.quantity"); ok && s.Name == "reserve-stock" {
			if f, _ := a.Value.Value.(float64); f == 3 {
				root = s
			}
		}
	}
	if root.Name == "" {
		failf("[no traceparent] no reserve-stock span with shop.quantity 3: a request without a traceparent must still be traced")
	}
	checkChain("no traceparent", root.SpanContext.TraceID, "", "ABC-123", 3)

	vals, ok := counter(fm, "shop.checkout.requests")
	if !ok {
		failf("the frontend's metrics in %s have no metric named shop.checkout.requests. Is a meter provider installed, and shut down (flushed) on exit?", fm)
	}
	if vals["ok"] != 5 || vals["out_of_stock"] != 1 {
		failf("shop.checkout.requests: outcome=ok is %v and outcome=out_of_stock is %v, want 5 and 1. Every request counts, sampled or not.", vals["ok"], vals["out_of_stock"])
	}
}
GO
( cd "$T/checker" && GOFLAGS= go mod init verify/checker >/dev/null 2>&1 && GOFLAGS= go build -o "$T/checker.bin" . ) >"$T/.out" 2>&1 \
    || { show "$T/.out"; unrunnable "could not build the verify checker."; }

info "starting both services and sending traced requests"
mkdir -p "$T/data"
"$T/checker.bin" "$T/bin/frontend" "$T/bin/inventory" "$T/data" 2>"$T/.out"; rc=$?
[ $rc = 2 ] && { show "$T/.out"; unrunnable "the checker could not start."; }
[ $rc = 0 ] || { show "$T/.out"; fail "the telemetry does not meet the contract."; }

pass "each request produces one connected trace across both services, sampling is honoured, and requests are counted."
