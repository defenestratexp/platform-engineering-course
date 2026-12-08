#!/usr/bin/env bash
# Grades the MCP server in work/. Everything runs offline, on a temporary copy:
#   1. work/ must build (go build), gofmt -l must list nothing, go vet must be clean
#   2. a hidden MCP client, written below as a Go test, starts the binary over stdio
#      with a catalog and policy of its own (not the samples), then checks discovery,
#      the tool list and its schemas (and that no write tools exist), tool calls that
#      succeed and fail, resources, every protocol error (unknown method, missing _meta,
#      unsupported version, legacy initialize, bad JSON, invalid requests), that
#      notifications get no answer, pipelined requests, stdout purity, and shutdown on
#      stdin EOF
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
export GOTOOLCHAIN=local GOPROXY=off

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/src" "$T/check"
cp -R "$W/." "$T/src/"
show() { sed 's/^/    /' "$1" | head -n "${2:-30}" >&2; }

info "go build, gofmt, go vet"
( cd "$T/src" && go build -o "$T/catalog-mcp" . ) >"$T/.out" 2>&1 || { show "$T/.out"; fail "work/ does not build (it must be a main package)."; }
unformatted=$(cd "$T/src" && gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')(run gofmt -w)"
( cd "$T/src" && go vet ./... ) >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }

printf 'module mcpcheck\n\ngo 1.25\n' > "$T/check/go.mod"
cat > "$T/check/check_test.go" <<'GO'
package mcpcheck

// Hidden checks for the l03 challenge: an MCP client that starts your server over stdio
// with a catalog and policy of its own, and checks every response.

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"os"
	"os/exec"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"
)

const version = "2026-07-28"

var meta = map[string]any{
	"io.modelcontextprotocol/protocolVersion":    version,
	"io.modelcontextprotocol/clientInfo":         map[string]any{"name": "verify", "version": "1.0.0"},
	"io.modelcontextprotocol/clientCapabilities": map[string]any{},
}

const catalog = `{"services": [
 {"name": "ledger", "team": "finance", "tier": "tier1",
  "slo": {"availability": 99.9, "latency_p99_ms": 200, "window_days": 28}, "current": {"availability": 99.7, "latency_p99_ms": 230}},
 {"name": "auth", "team": "identity", "tier": "tier1",
  "slo": {"availability": 99.95, "latency_p99_ms": 150, "window_days": 28}, "current": {"availability": 99.97, "latency_p99_ms": 90}},
 {"name": "docs", "team": "developer-experience", "tier": "tier3",
  "slo": {"availability": 99.0, "latency_p99_ms": 1000, "window_days": 7}, "current": {"availability": 99.5, "latency_p99_ms": 400}},
 {"name": "metrics-api", "team": "observability", "tier": "tier2",
  "slo": {"availability": 99.5, "latency_p99_ms": 400, "window_days": 28}, "current": {"availability": 99.5, "latency_p99_ms": 380}},
 {"name": "billing", "team": "finance", "tier": "tier2",
  "slo": {"availability": 99.8, "latency_p99_ms": 600, "window_days": 28}, "current": {"availability": 99.85, "latency_p99_ms": 700}}
]}`

const policy = "# Reliability policy (verify)\n\nBudgets are computed per window.\nNo tool may change an objective.\n"

type proc struct {
	t      *testing.T
	cmd    *exec.Cmd
	stdin  io.WriteCloser
	lines  chan string
	stderr *bytes.Buffer
	done   chan struct{} // closed when the process has exited
	err    error         // its exit error, valid after done is closed
}

func paths(t *testing.T) (bin, cat, pol string) {
	bin = os.Getenv("MCP_BIN")
	dir := t.TempDir()
	cat, pol = dir+"/catalog.json", dir+"/policy.md"
	os.WriteFile(cat, []byte(catalog), 0o644)
	os.WriteFile(pol, []byte(policy), 0o644)
	return
}

func start(t *testing.T) *proc {
	t.Helper()
	bin, cat, pol := paths(t)
	cmd := exec.Command(bin, "-catalog", cat, "-policy", pol)
	stdin, _ := cmd.StdinPipe()
	stdout, _ := cmd.StdoutPipe()
	p := &proc{t: t, cmd: cmd, stdin: stdin, lines: make(chan string, 1000), stderr: &bytes.Buffer{}, done: make(chan struct{})}
	cmd.Stderr = p.stderr
	if err := cmd.Start(); err != nil {
		t.Fatalf("starting the server: %v", err)
	}
	go func() {
		sc := bufio.NewScanner(stdout)
		sc.Buffer(make([]byte, 64*1024), 8<<20)
		for sc.Scan() {
			p.lines <- sc.Text()
		}
		close(p.lines)
		p.err = cmd.Wait()
		close(p.done)
	}()
	t.Cleanup(func() {
		stdin.Close()
		select {
		case <-p.done:
		case <-time.After(3 * time.Second):
			cmd.Process.Kill()
		}
	})
	return p
}

func (p *proc) send(s string) {
	p.t.Helper()
	if _, err := io.WriteString(p.stdin, s+"\n"); err != nil {
		p.t.Fatalf("the server stopped reading its stdin (%v) before this request (%d bytes): it exited or its read loop ended early. stderr: %s", err, len(s), tail(p.stderr))
	}
}

func tail(b *bytes.Buffer) string {
	s := b.String()
	if len(s) > 600 {
		s = "..." + s[len(s)-600:]
	}
	return strings.TrimSpace(s)
}

// next reads the next stdout line, which must be one JSON-RPC 2.0 object.
func (p *proc) next(what string) map[string]any {
	p.t.Helper()
	select {
	case line, ok := <-p.lines:
		if !ok {
			p.t.Fatalf("%s: the server closed stdout (exited?) instead of answering. stderr: %s", what, tail(p.stderr))
		}
		var m map[string]any
		if err := json.Unmarshal([]byte(line), &m); err != nil {
			p.t.Fatalf("%s: stdout line is not a JSON object: %q. Only MCP messages may go to stdout; logs go to stderr", what, trunc(line))
		}
		if m["jsonrpc"] != "2.0" {
			p.t.Fatalf("%s: message without \"jsonrpc\": \"2.0\": %s", what, trunc(line))
		}
		return m
	case <-time.After(3 * time.Second):
		p.t.Fatalf("%s: no response within 3s. stderr: %s", what, tail(p.stderr))
	}
	return nil
}

func trunc(s string) string {
	if len(s) > 300 {
		return s[:300] + "..."
	}
	return s
}

func req(id any, method string, params map[string]any) string {
	m := map[string]any{"jsonrpc": "2.0", "id": id, "method": method}
	if params != nil {
		m["params"] = params
	}
	b, _ := json.Marshal(m)
	return string(b)
}

func withMeta(params map[string]any) map[string]any {
	out := map[string]any{"_meta": meta}
	for k, v := range params {
		out[k] = v
	}
	return out
}

// call sends one request and returns the response, which must carry the same id.
func (p *proc) call(id any, method string, params map[string]any) map[string]any {
	p.t.Helper()
	p.send(req(id, method, params))
	r := p.next(method)
	want, _ := json.Marshal(id)
	got, _ := json.Marshal(r["id"])
	if string(got) != string(want) {
		p.t.Fatalf("%s: response id is %s; want %s, the request's id, unchanged (same type too)", method, got, want)
	}
	_, hasRes := r["result"]
	_, hasErr := r["error"]
	if hasRes == hasErr {
		p.t.Fatalf("%s: response must have exactly one of result and error: %v", method, r)
	}
	return r
}

func result(t *testing.T, r map[string]any, what string) map[string]any {
	t.Helper()
	res, ok := r["result"].(map[string]any)
	if !ok {
		t.Fatalf("%s: want a result, got %v", what, r)
	}
	if res["resultType"] != "complete" {
		t.Errorf("%s: result.resultType = %v; want \"complete\" (required on every result in %s)", what, res["resultType"], version)
	}
	return res
}

func rpcErr(t *testing.T, r map[string]any, code int, what string) map[string]any {
	t.Helper()
	e, ok := r["error"].(map[string]any)
	if !ok {
		t.Errorf("%s: want a JSON-RPC error %d, got %v", what, code, r)
		return nil
	}
	if c, _ := e["code"].(float64); int(c) != code {
		t.Errorf("%s: error code %v; want %d (message %q)", what, e["code"], code, e["message"])
	}
	if m, _ := e["message"].(string); m == "" {
		t.Errorf("%s: error has no message", what)
	}
	return e
}

// tool calls a tool and returns the result, its text, and isError.
func (p *proc) tool(id any, name string, args any) (map[string]any, string, bool) {
	p.t.Helper()
	params := withMeta(map[string]any{"name": name})
	if args != nil {
		params["arguments"] = args
	}
	r := p.call(id, "tools/call", params)
	res := result(p.t, r, "tools/call "+name)
	content, _ := res["content"].([]any)
	if len(content) == 0 {
		p.t.Fatalf("tools/call %s: result has no content: %v", name, res)
	}
	c0, _ := content[0].(map[string]any)
	if c0["type"] != "text" {
		p.t.Errorf("tools/call %s: content[0].type = %v; want text", name, c0["type"])
	}
	text, _ := c0["text"].(string)
	isErr, _ := res["isError"].(bool)
	return res, text, isErr
}

func TestVerifyProtocol(t *testing.T) {
	p := start(t)

	// --- discovery -------------------------------------------------------------
	r := result(t, p.call("discover-1", "server/discover", withMeta(nil)), "server/discover")
	sv, _ := r["supportedVersions"].([]any)
	if !slices.Contains(sv, any(version)) {
		t.Errorf("server/discover supportedVersions = %v; want it to include %q", r["supportedVersions"], version)
	}
	caps, _ := r["capabilities"].(map[string]any)
	if _, ok := caps["tools"].(map[string]any); !ok {
		t.Errorf("server/discover capabilities = %v; want a tools object", caps)
	}
	if _, ok := caps["resources"].(map[string]any); !ok {
		t.Errorf("server/discover capabilities = %v; want a resources object", caps)
	}
	m, _ := r["_meta"].(map[string]any)
	si, _ := m["io.modelcontextprotocol/serverInfo"].(map[string]any)
	if n, _ := si["name"].(string); n == "" {
		t.Errorf("server/discover result _meta has no io.modelcontextprotocol/serverInfo with a name: %v", r["_meta"])
	}

	// --- tools/list ---------------------------------------------------------------
	r = result(t, p.call(2, "tools/list", withMeta(nil)), "tools/list")
	tools, _ := r["tools"].([]any)
	var names []string
	byName := map[string]map[string]any{}
	for _, x := range tools {
		td, _ := x.(map[string]any)
		n, _ := td["name"].(string)
		names = append(names, n)
		byName[n] = td
	}
	if s := slices.Sorted(slices.Values(names)); !slices.Equal(s, []string{"get_service_slo", "list_services"}) {
		t.Fatalf("tools/list names = %v; want exactly list_services and get_service_slo (read-only tools only: no write tools at all)", names)
	}
	for n, td := range byName {
		if d, _ := td["description"].(string); len(d) < 20 {
			t.Errorf("tool %s: description %q is too thin for a model to choose by", n, d)
		}
		is, _ := td["inputSchema"].(map[string]any)
		if is["type"] != "object" {
			t.Errorf("tool %s: inputSchema.type = %v; want object", n, is["type"])
		}
		if is["additionalProperties"] != false {
			t.Errorf("tool %s: inputSchema should set additionalProperties: false", n)
		}
		an, _ := td["annotations"].(map[string]any)
		if an["readOnlyHint"] != true || an["destructiveHint"] == true {
			t.Errorf("tool %s: annotations = %v; want readOnlyHint true and destructiveHint not true", n, an)
		}
	}
	if is, _ := byName["get_service_slo"]["inputSchema"].(map[string]any); is != nil {
		req, _ := is["required"].([]any)
		if !slices.Contains(req, any("service")) {
			t.Errorf("get_service_slo inputSchema.required = %v; want [service]", is["required"])
		}
	}
	if is, _ := byName["list_services"]["inputSchema"].(map[string]any); is != nil {
		props, _ := is["properties"].(map[string]any)
		tier, _ := props["tier"].(map[string]any)
		if !reflect.DeepEqual(tier["enum"], []any{"tier1", "tier2", "tier3"}) {
			t.Errorf("list_services inputSchema.properties.tier.enum = %v; want [tier1 tier2 tier3]", tier["enum"])
		}
		if _, ok := props["team"]; !ok {
			t.Errorf("list_services inputSchema has no team property")
		}
	}
	again := result(t, p.call(3, "tools/list", withMeta(nil)), "tools/list again")
	a1, _ := json.Marshal(r["tools"])
	a2, _ := json.Marshal(again["tools"])
	if string(a1) != string(a2) {
		t.Errorf("two tools/list calls returned different lists; the order must be deterministic (prompt caches and client caches depend on it)")
	}

	// --- list_services ------------------------------------------------------------
	type svc struct{ Name, Team, Tier string }
	listed := func(id any, args any) ([]svc, bool, string) {
		res, text, isErr := p.tool(id, "list_services", args)
		if isErr {
			return nil, true, text
		}
		sc, _ := res["structuredContent"].(map[string]any)
		raw, _ := json.Marshal(sc["services"])
		var out []svc
		if sc == nil || sc["services"] == nil || json.Unmarshal(raw, &out) != nil {
			t.Errorf("list_services: structuredContent = %v; want {\"services\": [{name, team, tier}, ...]}", res["structuredContent"])
		}
		var fromText any
		if json.Unmarshal([]byte(text), &fromText) != nil || !reflect.DeepEqual(fromText, res["structuredContent"]) {
			t.Errorf("list_services: content[0].text should be the structuredContent serialised as JSON; got %q", trunc(text))
		}
		return out, false, text
	}
	all, isErr, text := listed(10, map[string]any{})
	want := []svc{{"auth", "identity", "tier1"}, {"billing", "finance", "tier2"}, {"docs", "developer-experience", "tier3"}, {"ledger", "finance", "tier1"}, {"metrics-api", "observability", "tier2"}}
	if isErr || !reflect.DeepEqual(all, want) {
		t.Errorf("list_services {} = %v (isError %v, %q); want every service sorted by name: %v", all, isErr, text, want)
	}
	if got, _, _ := listed(11, nil); !reflect.DeepEqual(got, want) {
		t.Errorf("list_services with no arguments field = %v; want every service", got)
	}
	if got, _, _ := listed(12, map[string]any{"team": "finance"}); !reflect.DeepEqual(got, []svc{want[1], want[3]}) {
		t.Errorf("list_services {team: finance} = %v", got)
	}
	if got, _, _ := listed(13, map[string]any{"tier": "tier1", "team": "identity"}); !reflect.DeepEqual(got, []svc{want[0]}) {
		t.Errorf("list_services {tier: tier1, team: identity} = %v", got)
	}
	res, _, _ := p.tool(14, "list_services", map[string]any{"team": "nobody"})
	if sc, _ := res["structuredContent"].(map[string]any); sc == nil || sc["services"] == nil || len(sc["services"].([]any)) != 0 {
		t.Errorf("list_services {team: nobody} structuredContent = %v; want an empty list [], not null", res["structuredContent"])
	}
	if _, text, isErr := p.tool(15, "list_services", map[string]any{"tier": "tier9"}); !isErr || !strings.Contains(text, "tier") {
		t.Errorf("list_services {tier: tier9} = isError %v, %q; input validation errors are tool results with isError true, naming the field", isErr, text)
	}

	// --- get_service_slo ----------------------------------------------------------------
	checkSLO := func(id any, name string, avail, p99, curAvail, curP99 float64, window int, tier string, budget float64) {
		res, text, isErr := p.tool(id, "get_service_slo", map[string]any{"service": name})
		if isErr {
			t.Errorf("get_service_slo %s: isError with %q", name, text)
			return
		}
		sc, _ := res["structuredContent"].(map[string]any)
		obj, _ := sc["objectives"].(map[string]any)
		cur, _ := sc["current"].(map[string]any)
		f := func(v any) float64 { x, _ := v.(float64); return x }
		if sc["service"] != name || sc["tier"] != tier || f(obj["availability"]) != avail || f(obj["latency_p99_ms"]) != p99 ||
			int(f(obj["window_days"])) != window || f(cur["availability"]) != curAvail || f(cur["latency_p99_ms"]) != curP99 {
			t.Errorf("get_service_slo %s structuredContent = %v; want service, tier, objectives {availability, latency_p99_ms, window_days} and current {availability, latency_p99_ms} from the catalog", name, sc)
		}
		if b, ok := sc["error_budget_remaining"].(float64); !ok || math.Abs(b-budget) > 0.001 {
			t.Errorf("get_service_slo %s error_budget_remaining = %v; want %.3f", name, sc["error_budget_remaining"], budget)
		}
		var fromText any
		if json.Unmarshal([]byte(text), &fromText) != nil || !reflect.DeepEqual(fromText, res["structuredContent"]) {
			t.Errorf("get_service_slo: content[0].text should be the structuredContent serialised as JSON")
		}
	}
	checkSLO(20, "auth", 99.95, 150, 99.97, 90, 28, "tier1", 0.4)
	checkSLO("slo-ledger", "ledger", 99.9, 200, 99.7, 230, 28, "tier1", -2.0)
	checkSLO(22, "metrics-api", 99.5, 400, 99.5, 380, 28, "tier2", 0)
	checkSLO(23, "docs", 99.0, 1000, 99.5, 400, 7, "tier3", 0.5)

	bad := []struct {
		args any
		must string
		what string
	}{
		{map[string]any{"service": "payroll"}, "payroll", "an unknown service (name it, and say how to find valid names)"},
		{map[string]any{}, "service", "a missing required argument"},
		{map[string]any{"service": 5}, "service", "a number where a string belongs"},
		{map[string]any{"service": "auth", "verbose": true}, "verbose", "an argument the schema does not allow"},
	}
	for i, b := range bad {
		if _, text, isErr := p.tool(30+i, "get_service_slo", b.args); !isErr || !strings.Contains(text, b.must) {
			t.Errorf("get_service_slo with %s = isError %v, %q; want a tool result with isError true mentioning %q", b.what, isErr, text, b.must)
		}
	}
	long := strings.Repeat("x", 200_000)
	if _, text, isErr := p.tool(35, "get_service_slo", map[string]any{"service": long}); !isErr {
		t.Errorf("get_service_slo with a 200 KB name = isError false (%d bytes); want an error result (and no crash: a request line can be longer than bufio.Scanner's default 64 KB)", len(text))
	}

	// --- protocol errors -------------------------------------------------------------
	e := rpcErr(t, p.call(40, "tools/call", withMeta(map[string]any{"name": "delete_service", "arguments": map[string]any{"service": "auth"}})), -32602, "tools/call of an unknown tool")
	if e != nil && !strings.Contains(fmt.Sprint(e["message"]), "delete_service") {
		t.Errorf("unknown tool error message %q should name the tool", e["message"])
	}
	rpcErr(t, p.call(41, "tools/call", withMeta(map[string]any{"arguments": map[string]any{}})), -32602, "tools/call without a name")
	rpcErr(t, p.call(42, "tools/delete", withMeta(nil)), -32601, "an unknown method")
	rpcErr(t, p.call(43, "tools/list", map[string]any{}), -32602, "a request without _meta")
	rpcErr(t, p.call(44, "tools/list", nil), -32602, "a request without params")
	rpcErr(t, p.call(45, "tools/list", map[string]any{"_meta": map[string]any{"io.modelcontextprotocol/protocolVersion": version}}), -32602, "_meta without clientCapabilities")
	e = rpcErr(t, p.call(46, "tools/list", map[string]any{"_meta": map[string]any{
		"io.modelcontextprotocol/protocolVersion": "2025-11-25", "io.modelcontextprotocol/clientCapabilities": map[string]any{}}}), -32022, "an unsupported protocol version")
	if e != nil {
		d, _ := e["data"].(map[string]any)
		sup, _ := d["supported"].([]any)
		if !slices.Contains(sup, any(version)) || d["requested"] != "2025-11-25" {
			t.Errorf("unsupported-version error data = %v; want {\"supported\": [..., %q], \"requested\": \"2025-11-25\"}", e["data"], version)
		}
	}
	r = p.call(47, "initialize", map[string]any{"protocolVersion": "2025-11-25", "capabilities": map[string]any{}, "clientInfo": map[string]any{"name": "old", "version": "0.1"}})
	if e, ok := r["error"].(map[string]any); !ok {
		t.Errorf("a legacy initialize request got %v; want a JSON-RPC error (this server is stateless)", r)
	} else if b, _ := json.Marshal(e); !strings.Contains(string(b), version) {
		t.Errorf("the error for a legacy initialize = %s; it should name the supported version (%s), the only clue a legacy client can show its user", b, version)
	}

	// --- resources ---------------------------------------------------------------------
	r = result(t, p.call(50, "resources/list", withMeta(nil)), "resources/list")
	rs, _ := r["resources"].([]any)
	found := false
	for _, x := range rs {
		rr, _ := x.(map[string]any)
		if rr["uri"] == "catalog://policies/slo" {
			found = true
			if rr["mimeType"] != "text/markdown" || rr["name"] == nil || rr["name"] == "" {
				t.Errorf("resource %v: want mimeType text/markdown and a name", rr)
			}
		}
	}
	if !found {
		t.Errorf("resources/list = %v; want catalog://policies/slo", r["resources"])
	}
	r = result(t, p.call(51, "resources/read", withMeta(map[string]any{"uri": "catalog://policies/slo"})), "resources/read")
	cs, _ := r["contents"].([]any)
	if len(cs) != 1 {
		t.Errorf("resources/read contents = %v; want one item", r["contents"])
	} else if c, _ := cs[0].(map[string]any); c["text"] != policy || c["uri"] != "catalog://policies/slo" || c["mimeType"] != "text/markdown" {
		t.Errorf("resources/read content = %v; want the -policy file's text, its uri and mimeType text/markdown", c)
	}
	rpcErr(t, p.call(52, "resources/read", withMeta(map[string]any{"uri": "catalog://policies/../../etc/passwd"})), -32602, "resources/read of an unknown uri")

	// --- framing ---------------------------------------------------------------------
	p.send(`{"jsonrpc": "2.0", "id": 60, "method": "tools/list", "params": `)
	r = p.next("a line that is not JSON")
	rpcErr(t, r, -32700, "a line that is not JSON")
	if id, ok := r["id"]; ok && id != nil {
		t.Errorf("parse error response id = %v; want null (or absent): the id couldn't be read", id)
	}
	p.send(`{"jsonrpc":"2.0","id":62}`)
	r = p.next("a request without a method")
	rpcErr(t, r, -32600, "a request without a method")
	if r["id"] != float64(62) {
		t.Errorf("invalid request response id = %v; want 62", r["id"])
	}
	p.send(`{"jsonrpc":"1.0","id":63,"method":"tools/list","params":{"_meta":{}}}`)
	rpcErr(t, p.next("jsonrpc 1.0"), -32600, `a request with "jsonrpc": "1.0"`)
	p.send(`[]`)
	rpcErr(t, p.next("a JSON array"), -32600, "a JSON array (batches are not part of MCP)")

	// --- notifications are never answered ----------------------------------------------
	p.send(`{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":99,"reason":"user gave up"}}`)
	p.send(`{"jsonrpc":"2.0","method":"notifications/something_new"}`)
	r = p.call(70, "server/discover", withMeta(nil))
	result(t, r, "server/discover after two notifications")

	// --- pipelining: many requests before reading any response --------------------------
	for i := range 25 {
		p.send(req(100+i, "tools/call", withMeta(map[string]any{"name": "get_service_slo", "arguments": map[string]any{"service": "auth"}})))
	}
	seen := map[int]bool{}
	for range 25 {
		r := p.next("pipelined requests")
		id, _ := r["id"].(float64)
		if id < 100 || id >= 125 || seen[int(id)] {
			t.Fatalf("pipelined responses: unexpected or repeated id %v", r["id"])
		}
		seen[int(id)] = true
	}

	// --- shutdown: closing stdin is the signal ------------------------------------------
	p.stdin.Close()
	select {
	case <-p.done:
		if p.err != nil {
			t.Errorf("after stdin closed the server exited with %v; want exit status 0", p.err)
		}
	case <-time.After(3 * time.Second):
		t.Errorf("the server did not exit within 3s of stdin closing (stdin EOF is MCP's shutdown signal on stdio)")
	}
	for line := range p.lines {
		t.Errorf("unexpected output after the last request: %q", trunc(line))
	}
}

func TestVerifyStartup(t *testing.T) {
	bin, cat, pol := paths(t)
	for _, args := range [][]string{{"-policy", pol}, {"-catalog", cat}, {"-catalog", cat + ".missing", "-policy", pol}} {
		cmd := exec.Command(bin, args...)
		stdin, _ := cmd.StdinPipe()
		var out bytes.Buffer
		cmd.Stdout = &out
		cmd.Start()
		done := make(chan error, 1)
		go func() { done <- cmd.Wait() }()
		select {
		case err := <-done:
			if err == nil {
				t.Errorf("catalog-mcp %v exited 0; want a non-zero exit when a required file is missing", args)
			}
			if out.Len() > 0 {
				t.Errorf("catalog-mcp %v wrote %q to stdout; errors go to stderr", args, trunc(out.String()))
			}
		case <-time.After(3 * time.Second):
			cmd.Process.Kill()
			t.Errorf("catalog-mcp %v kept running; it should fail at startup when a required file is missing", args)
		}
		stdin.Close()
	}
}
GO

info "running the hidden MCP client against your server"
if ! ( cd "$T/check" && MCP_BIN="$T/catalog-mcp" go test -count=1 -timeout 120s ./... ) >"$T/.out" 2>&1; then
    grep -E '^(\s+check_test\.go:[0-9]+:|--- FAIL|panic:)' "$T/.out" | sed 's/check_test\.go:[0-9]*: //' | head -n 40 | sed 's/^/    /' >&2
    fail "the server does not meet the contract (list above)."
fi

pass "the server speaks MCP 2026-07-28 over stdio: discovery, read-only tools, a resource, and every error path."
