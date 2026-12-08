#!/usr/bin/env bash
# l03 verify: grades the three services in work/. Everything runs on a temporary copy,
# offline, with the standard library only:
#   1. gofmt, go vet, go test (your own tests, if any; with -race when available)
#   2. the services are built and started on free ports, each writing spans to its own
#      TRACE_FILE and logs to captured stdout/stderr. A checker program (below) sends ten
#      orders (with a traceparent, without one, with two invalid ones, and six at once),
#      stops the services with SIGTERM, then checks every trace's shape and every log line.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
export GOTOOLCHAIN=local GOPROXY=off GOFLAGS=

T=$(mktemp -d)
cleanup() {
    pkill -KILL -f "$T/bin/" 2>/dev/null
    rm -rf "$T"
}
trap cleanup EXIT
mkdir -p "$T/src" "$T/bin" "$T/run" && cp -R "$W/." "$T/src/"
cd "$T/src"
show() { sed 's/^/    /' "$1" | head -n 30 >&2; }

info "gofmt, go vet, go test"
unformatted=$(find . -name '*.go' -exec gofmt -l {} + 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }
race=-race
cc=$(go env CC); cc=${cc%% *}
if [ "$(go env CGO_ENABLED)" != 1 ] || ! command -v "${cc:-gcc}" >/dev/null 2>&1; then
    race=""; info "race detector unavailable (it needs cgo and a C compiler); testing without -race"
fi
go test $race -count=1 ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go test fails."; }
for svc in gateway orders inventory; do
    go build $race -o "$T/bin/$svc" "./cmd/$svc" >"$T/.out" 2>&1 || { show "$T/.out"; fail "go build ./cmd/$svc failed."; }
done

mkdir -p "$T/checker"
cat > "$T/checker/main.go" <<'GO'
package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"regexp"
	"sort"
	"strings"
	"sync"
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

type span struct {
	TraceID      string            `json:"trace_id"`
	SpanID       string            `json:"span_id"`
	ParentSpanID string            `json:"parent_span_id"`
	Name         string            `json:"name"`
	Kind         string            `json:"kind"`
	Service      string            `json:"service"`
	Attributes   map[string]string `json:"attributes"`
}

func (s span) String() string {
	return fmt.Sprintf("%s %q (%s, trace %s, span %s, parent %q)", s.Service, s.Name, s.Kind, s.TraceID, s.SpanID, s.ParentSpanID)
}

var services = []string{"gateway", "orders", "inventory"}

func start(dir, name, bin string, args ...string) *exec.Cmd {
	c := exec.Command(bin, args...)
	c.Env = append(os.Environ(), "TRACE_FILE="+dir+"/"+name+".spans")
	stdout, _ := os.Create(dir + "/" + name + ".stdout")
	stderr, _ := os.Create(dir + "/" + name + ".stderr")
	c.Stdout, c.Stderr = stdout, stderr
	if err := c.Start(); err != nil {
		failf("cannot start %s: %v", name, err)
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

type order struct {
	label       string
	id          string
	items       []string
	traceparent string
	trace       string // expected trace ID; "" = a new one
	parent      string // expected parent of the gateway server span; "" = none
}

func hex32(i int) string { return fmt.Sprintf("%032x", 0x4bf92f3577b34da6+i*7919) }
func hex16(i int) string { return fmt.Sprintf("%016x", 0x00f067aa0ba902b7+i*104729) }

var (
	reTrace = regexp.MustCompile(`^[0-9a-f]{32}$`)
	reSpan  = regexp.MustCompile(`^[0-9a-f]{16}$`)
)

func main() {
	bins, dir := os.Args[1], os.Args[2]
	gw, od, inv := freePort(), freePort(), freePort()
	pInv := start(dir, "inventory", bins+"/inventory", "-addr", inv)
	pOrd := start(dir, "orders", bins+"/orders", "-addr", od, "-inventory", "http://"+inv)
	pGw := start(dir, "gateway", bins+"/gateway", "-addr", gw, "-orders", "http://"+od)
	waitPort(inv, "inventory")
	waitPort(od, "orders")
	waitPort(gw, "gateway")

	orders := []order{
		{label: "traced, 3 items", id: "o-1", items: []string{"apple", "pear", "plum"}, traceparent: "00-" + hex32(1) + "-" + hex16(1) + "-01", trace: hex32(1), parent: hex16(1)},
		{label: "no traceparent", id: "o-2", items: []string{"fig"}},
		{label: "all-zero trace ID (invalid)", id: "o-3", items: []string{"kiwi", "lime"}, traceparent: "00-00000000000000000000000000000000-" + hex16(3) + "-01"},
		{label: "version ff (invalid)", id: "o-4", items: []string{"date"}, traceparent: "ff-" + hex32(4) + "-" + hex16(4) + "-01"},
	}
	for i := 5; i <= 10; i++ {
		orders = append(orders, order{
			label: fmt.Sprintf("concurrent #%d", i), id: fmt.Sprintf("o-%d", i),
			items:       []string{fmt.Sprintf("sku-%d-a", i), fmt.Sprintf("sku-%d-b", i)},
			traceparent: "00-" + hex32(i) + "-" + hex16(i) + "-01", trace: hex32(i), parent: hex16(i),
		})
	}

	client := &http.Client{Timeout: 10 * time.Second}
	send := func(o order) error {
		req, _ := http.NewRequest(http.MethodGet, fmt.Sprintf("http://%s/order?id=%s&items=%s", gw, o.id, strings.Join(o.items, ",")), nil)
		if o.traceparent != "" {
			req.Header.Set("traceparent", o.traceparent)
		}
		resp, err := client.Do(req)
		if err != nil {
			return fmt.Errorf("[%s] GET /order: %v", o.label, err)
		}
		b, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		if resp.StatusCode != 200 {
			return fmt.Errorf("[%s] GET /order returned %d (%s), want 200. The services' behaviour must not change", o.label, resp.StatusCode, bytes.TrimSpace(b))
		}
		return nil
	}
	for _, o := range orders[:4] {
		if err := send(o); err != nil {
			failf("%v", err)
		}
	}
	var wg sync.WaitGroup
	errs := make(chan error, len(orders))
	for _, o := range orders[4:] {
		wg.Add(1)
		go func() { defer wg.Done(); errs <- send(o) }()
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		if err != nil {
			failf("%v", err)
		}
	}
	stop(pGw, "gateway")
	stop(pOrd, "orders")
	stop(pInv, "inventory")

	// ------------------------------------------------------------ spans ----
	var all []span
	known := map[string]bool{} // service/trace/span
	for _, svc := range services {
		f, err := os.Open(dir + "/" + svc + ".spans")
		if err != nil {
			failf("%s wrote no spans to $TRACE_FILE: %v", svc, err)
		}
		sc := bufio.NewScanner(f)
		sc.Buffer(make([]byte, 1<<20), 1<<20)
		for sc.Scan() {
			var s span
			if err := json.Unmarshal(sc.Bytes(), &s); err != nil {
				failf("%s's span file has a line that is not JSON: %q", svc, sc.Text())
			}
			if s.Service != svc {
				failf("a span in %s's span file says service %q", svc, s.Service)
			}
			all = append(all, s)
			known[svc+"/"+s.TraceID+"/"+s.SpanID] = true
		}
		f.Close()
	}
	inTrace := func(trace string) []span {
		var out []span
		for _, s := range all {
			if s.TraceID == trace {
				out = append(out, s)
			}
		}
		return out
	}
	dump := func(ss []span) string {
		var lines []string
		for _, s := range ss {
			lines = append(lines, s.String())
		}
		sort.Strings(lines)
		return "\n    " + strings.Join(lines, "\n    ")
	}
	pick := func(label string, ss []span, desc string, ok func(span) bool) []span {
		var hit []span
		for _, s := range ss {
			if ok(s) {
				hit = append(hit, s)
			}
		}
		return hit
	}
	one := func(label string, ss []span, desc string, ok func(span) bool) span {
		hit := pick(label, ss, desc, ok)
		if len(hit) != 1 {
			failf("[%s] want exactly one %s in the trace, found %d. Spans in this trace:%s", label, desc, len(hit), dump(ss))
		}
		return hit[0]
	}

	traces := map[string]string{} // order id -> trace id
	for _, o := range orders {
		trace := o.trace
		if trace == "" {
			// find the trace through the gateway: it is the only service that sees the
			// request first. Its server span must be a root.
			for _, s := range all {
				if s.Service == "inventory" && s.Kind == "server" && s.Attributes["shop.item"] == o.items[0] {
					trace = s.TraceID
				}
			}
			if trace == "" {
				failf("[%s] the inventory recorded no server span for item %q", o.label, o.items[0])
			}
		}
		if !reTrace.MatchString(trace) || strings.Trim(trace, "0") == "" {
			failf("[%s] spans were recorded with trace ID %q; a trace ID is 32 lowercase hex digits and never all zeros", o.label, trace)
		}
		ss := inTrace(trace)
		if len(ss) == 0 {
			failf("[%s] the gateway did not continue the caller's trace: no service recorded a span with trace ID %s from the incoming traceparent %s", o.label, trace, o.traceparent)
		}
		gsrv := pick(o.label, ss, "", func(s span) bool { return s.Service == "gateway" && s.Kind == "server" })
		if len(gsrv) == 0 {
			if o.trace != "" {
				failf("[%s] the gateway did not continue the caller's trace: none of its spans has trace ID %s from the incoming traceparent %s. Spans in this trace:%s", o.label, trace, o.traceparent, dump(ss))
			}
			failf("[%s] the inventory's span for this order is not in the same trace as the gateway's spans (trace context was lost on the way). Spans in this trace:%s", o.label, dump(ss))
		}
		g := one(o.label, ss, `gateway server span "GET /order"`, func(s span) bool {
			return s.Service == "gateway" && s.Kind == "server" && s.Name == "GET /order"
		})
		if g.ParentSpanID != o.parent {
			if o.parent == "" {
				failf("[%s] the gateway's server span has parent %q; with no (or an invalid) traceparent it must start a new trace with no parent", o.label, g.ParentSpanID)
			}
			failf("[%s] the gateway's server span has parent %q, want %q (the parent-id in the incoming traceparent)", o.label, g.ParentSpanID, o.parent)
		}
		gc := one(o.label, ss, `gateway client span "call orders" whose parent is the gateway server span`, func(s span) bool {
			return s.Service == "gateway" && s.Kind == "client" && s.Name == "call orders" && s.ParentSpanID == g.SpanID
		})
		osrv := pick(o.label, ss, "", func(s span) bool { return s.Service == "orders" && s.Kind == "server" })
		if len(osrv) == 0 {
			failf("[%s] the orders service has no server span in trace %s: trace context did not cross gateway -> orders. Spans in this trace:%s", o.label, trace, dump(ss))
		}
		os_ := one(o.label, ss, `orders server span "POST /orders"`, func(s span) bool {
			return s.Service == "orders" && s.Kind == "server" && s.Name == "POST /orders"
		})
		if os_.ParentSpanID != gc.SpanID {
			failf("[%s] the orders server span's parent is %q, want %q (the gateway's client span \"call orders\", which made the call)", o.label, os_.ParentSpanID, gc.SpanID)
		}
		ocs := pick(o.label, ss, "", func(s span) bool { return s.Service == "orders" && s.Kind == "client" && s.Name == "call inventory" })
		if len(ocs) != len(o.items) {
			failf("[%s] want %d orders client spans \"call inventory\" (one per item) in the trace, found %d. Spans in this trace:%s", o.label, len(o.items), len(ocs), dump(ss))
		}
		parents := map[string]bool{}
		for _, c := range ocs {
			if c.ParentSpanID != os_.SpanID {
				failf("[%s] orders client span %s has parent %q, want %q (the orders server span)", o.label, c, c.ParentSpanID, os_.SpanID)
			}
			parents[c.SpanID] = true
		}
		isrv := pick(o.label, ss, "", func(s span) bool { return s.Service == "inventory" && s.Kind == "server" && s.Name == "POST /reserve" })
		if len(isrv) != len(o.items) {
			failf("[%s] want %d inventory server spans \"POST /reserve\" in the trace, found %d: trace context did not cross orders -> inventory for every call. Spans in this trace:%s", o.label, len(o.items), len(isrv), dump(ss))
		}
		for _, s := range isrv {
			if !parents[s.ParentSpanID] {
				failf("[%s] inventory span %s: its parent is not one of the orders client spans", o.label, s)
			}
			delete(parents, s.ParentSpanID)
		}
		if n := len(ss); n != 3+2*len(o.items) {
			failf("[%s] the trace has %d spans, want %d (gateway 2, orders 1 + one per item, inventory one per item). Spans in this trace:%s", o.label, n, 3+2*len(o.items), dump(ss))
		}
		traces[o.id] = trace
	}

	// ------------------------------------------------------------- logs ----
	perTrace := map[string]map[string]int{} // trace -> service -> lines
	for _, svc := range services {
		for _, stream := range []string{"stdout", "stderr"} {
			b, _ := os.ReadFile(dir + "/" + svc + "." + stream)
			for _, line := range strings.Split(strings.TrimRight(string(b), "\n"), "\n") {
				if strings.TrimSpace(line) == "" {
					continue
				}
				var rec map[string]any
				if err := json.Unmarshal([]byte(line), &rec); err != nil {
					failf("%s wrote a log line to %s that is not JSON: %q. Every line must be a structured (JSON) log record.", svc, stream, line)
				}
				msg, _ := rec["msg"].(string)
				if _, ok := rec["level"]; !ok || msg == "" {
					failf("%s log line has no level or msg: %s", svc, line)
				}
				if s, _ := rec["service"].(string); s != svc {
					failf("%s log line has service %q, want %q: %s", svc, rec["service"], svc, line)
				}
				if msg == "listening" || msg == "shutting down" {
					continue
				}
				tid, _ := rec["trace_id"].(string)
				sid, _ := rec["span_id"].(string)
				if !reTrace.MatchString(tid) || !reSpan.MatchString(sid) {
					failf("%s logged a line during a request without trace_id and span_id (32 and 16 lowercase hex digits): %s", svc, line)
				}
				if !known[svc+"/"+tid+"/"+sid] {
					failf("%s log line carries trace_id %s span_id %s, but %s recorded no such span. Log the IDs of the span that is current where the line is written: %s", svc, tid, sid, svc, line)
				}
				if perTrace[tid] == nil {
					perTrace[tid] = map[string]int{}
				}
				perTrace[tid][svc]++
			}
		}
	}
	for _, o := range orders {
		for _, svc := range services {
			if perTrace[traces[o.id]][svc] == 0 {
				failf("[%s] %s wrote no log line carrying this request's trace_id %s. Each service logs at least one line per request; keep them.", o.label, svc, traces[o.id])
			}
		}
	}
}
GO
( cd "$T/checker" && go mod init verify/checker >/dev/null 2>&1 && go build -o "$T/checker.bin" . ) >"$T/.out" 2>&1 \
    || { show "$T/.out"; unrunnable "could not build the verify checker."; }

info "starting the three services and sending ten orders"
"$T/checker.bin" "$T/bin" "$T/run" 2>"$T/.out"; rc=$?
[ $rc = 2 ] && { show "$T/.out"; unrunnable "the checker could not start."; }
if [ $rc != 0 ]; then
    show "$T/.out"
    # a data race in a service shows up on its stderr
    for svc in gateway orders inventory; do
        if grep -q 'WARNING: DATA RACE' "$T/run/$svc.stderr" 2>/dev/null; then
            info "$svc reported a data race:"; show "$T/run/$svc.stderr"
        fi
    done
    fail "traces or logs do not meet the contract."
fi
for svc in gateway orders inventory; do
    if grep -q 'WARNING: DATA RACE' "$T/run/$svc.stderr" 2>/dev/null; then
        show "$T/run/$svc.stderr"; fail "$svc has a data race."
    fi
done

pass "every order is one connected trace across three services, and every request log line carries its trace_id and span_id."
