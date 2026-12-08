#!/usr/bin/env bash
# Grades the triage agent in work/. Everything runs offline on a temporary copy, so
# your files are never changed:
#   1. the starter's triage_test.go, its data/ and the shared fake model
#      (internal/fakellm) are put back, so editing them doesn't help
#   2. the module must build, gofmt -l must list nothing, and go vet must be clean
#   3. hidden tests, written below as an external test package (triage_test), build their
#      own data directory, script the fake model through whole conversations, and check
#      what the agent sends back: tool results in order with the right IDs, errors the
#      model can act on, the allowlist, the approval gate, the step budget, bounded
#      parallelism with side-effecting tools run alone, timeouts, panics, truncation,
#      the final-answer schema, and the JSONL trace
#   4. go test must pass, with the race detector when cgo and a C compiler are present
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt

W="$DRILL_DIR/work"
FAKE="$DRILL_DIR/../../lib-fakellm/fakellm.go"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
[ -f "$FAKE" ] || unrunnable "the shared fake model ($FAKE) is missing from the repo."
export GOTOOLCHAIN=local GOPROXY=off

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cp -R "$W/." "$T/"
mkdir -p "$T/internal/fakellm"
rm -f "$T/internal/fakellm/"*.go
cp "$FAKE" "$T/internal/fakellm/fakellm.go"
cp "$DRILL_DIR/starter/triage_test.go" "$T/"
rm -rf "$T/data" && cp -R "$DRILL_DIR/starter/data" "$T/data"
cd "$T"
show() { sed 's/^/    /' "$1" | head -n "${2:-30}" >&2; }

info "go build, gofmt, go vet"
go build ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "the module does not build."; }
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')(run gofmt -w)"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }

cat > "$T/zz_verify_test.go" <<'GO'
package triage_test

// Hidden tests for the l02 challenge, added by verify.sh as zz_verify_test.go. They
// build their own data directory (not the sample in data/), script the fake model, and
// check what the agent sent back, what it ran, and what it traced.

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
	"unicode/utf8"

	"example.com/triage"
	"example.com/triage/internal/fakellm"
)

// ------------------------------------------------------------------- fixtures ----

func dataDir(t *testing.T) string {
	t.Helper()
	d := t.TempDir()
	os.MkdirAll(filepath.Join(d, "logs"), 0o755)
	var billing []string
	for i := 1; i <= 120; i++ {
		lvl, msg := "INFO", fmt.Sprintf("invoice batch %d ok", i)
		if i >= 60 && i%3 == 0 {
			lvl, msg = "ERROR", fmt.Sprintf("invoice batch %d failed: ledger timeout after 5000ms", i)
		}
		billing = append(billing, fmt.Sprintf("2026-11-20T09:%02d:%02dZ %s billing %s", i/60, i%60, lvl, msg))
	}
	os.WriteFile(filepath.Join(d, "logs", "billing.log"), []byte(strings.Join(billing, "\n")+"\n"), 0o644)
	os.WriteFile(filepath.Join(d, "logs", "ledger.log"), []byte("2026-11-20T09:00:59Z WARN ledger compaction running, writes slowed\n2026-11-20T09:01:30Z INFO ledger compaction done\n"), 0o644)
	os.WriteFile(filepath.Join(d, "logs", "catalog.log"), []byte("2026-11-20T09:00:00Z INFO catalog warm\n"), 0o644)
	os.WriteFile(filepath.Join(d, "secret.txt"), []byte("root:x:0:0 do not leak\n"), 0o644)
	pts := func(base, step float64) []map[string]any {
		var out []map[string]any
		for i := range 20 {
			out = append(out, map[string]any{"t": fmt.Sprintf("2026-11-20T09:%02d:00Z", i), "v": base + step*float64(i)})
		}
		return out
	}
	metrics := map[string]any{
		"billing": map[string]any{"error_rate": pts(0, 0.01), "p99_latency_ms": pts(100, 50), "rps": pts(5, 0)},
		"ledger":  map[string]any{"error_rate": pts(0, 0), "p99_latency_ms": pts(900, 10), "rps": pts(30, 0)},
	}
	b, _ := json.Marshal(metrics)
	os.WriteFile(filepath.Join(d, "metrics.json"), b, 0o644)
	deploys := `[
	 {"service":"ledger","version":"l-3.1.0","at":"2026-11-19T22:00:00Z","author":"x","change":"compaction schedule"},
	 {"service":"billing","version":"b-7.0.0","at":"2026-11-18T10:00:00Z","author":"y","change":"batch size 100"},
	 {"service":"billing","version":"b-7.2.0","at":"2026-11-20T08:45:00Z","author":"y","change":"batch size 500"},
	 {"service":"catalog","version":"c-1.9.0","at":"2026-11-20T07:00:00Z","author":"z","change":"cache ttl"},
	 {"service":"billing","version":"b-7.1.0","at":"2026-11-19T10:00:00Z","author":"y","change":"retry on ledger timeout"}
	]`
	os.WriteFile(filepath.Join(d, "deploys.json"), []byte(deploys), 0o644)
	return d
}

func config(url, dir string, trace *bytes.Buffer) triage.Config {
	c := triage.Config{
		ModelURL: url, Model: "fake-1", DataDir: dir, MaxSteps: 8, Parallelism: 3,
		ToolTimeout: 2 * time.Second, MaxResultBytes: 4096,
	}
	if trace != nil {
		c.Trace = trace
	}
	return c
}

func args(v any) string { b, _ := json.Marshal(v); return string(b) }

var goodAnswer = map[string]any{
	"service": "billing", "severity": "sev2",
	"root_cause": "b-7.2.0 raised the batch size to 500; batches time out on the ledger",
	"evidence":   []string{"deploy b-7.2.0 at 08:45", "ERROR invoice batch 60 failed: ledger timeout"},
	"next_steps": []string{"roll back billing to b-7.1.0"},
}

func final(id string) fakellm.ToolCall { return fakellm.Call(id, "final_answer", args(goodAnswer)) }

// toolMsgs returns the tool messages at the end of a request (the results of the last
// assistant message's calls).
func toolMsgs(r fakellm.Request) []fakellm.Message {
	var out []fakellm.Message
	for i := len(r.Messages) - 1; i >= 0 && r.Messages[i].Role == "tool"; i-- {
		out = append([]fakellm.Message{r.Messages[i]}, out...)
	}
	return out
}

func offered(r fakellm.Request) []string {
	var n []string
	for _, t := range r.Tools {
		n = append(n, t.Name)
	}
	sort.Strings(n)
	return n
}

type traceLine struct {
	Step         int     `json:"step"`
	Type         string  `json:"type"`
	Tool         string  `json:"tool"`
	CallID       string  `json:"call_id"`
	LatencyMS    float64 `json:"latency_ms"`
	OK           *bool   `json:"ok"`
	Error        string  `json:"error"`
	StopReason   string  `json:"stop_reason"`
	InputTokens  int     `json:"input_tokens"`
	OutputTokens int     `json:"output_tokens"`
}

func parseTrace(t *testing.T, b *bytes.Buffer) []traceLine {
	t.Helper()
	var out []traceLine
	for i, line := range strings.Split(strings.TrimRight(b.String(), "\n"), "\n") {
		if line == "" {
			t.Fatalf("trace line %d is empty", i+1)
		}
		var tl traceLine
		if err := json.Unmarshal([]byte(line), &tl); err != nil {
			t.Fatalf("trace line %d is not a JSON object: %q (%v)", i+1, line, err)
		}
		out = append(out, tl)
	}
	return out
}

func ofType(tl []traceLine, typ string) []traceLine {
	var out []traceLine
	for _, l := range tl {
		if l.Type == typ {
			out = append(out, l)
		}
	}
	return out
}

// ----------------------------------------------------------------------- tests ----

func TestVerifyConfigChecks(t *testing.T) {
	srv := fakellm.StartSteps(fakellm.Calls(final("f")))
	defer srv.Close()
	dir := dataDir(t)
	bad := map[string]func(*triage.Config){
		"empty ModelURL":       func(c *triage.Config) { c.ModelURL = "" },
		"MaxSteps 0":           func(c *triage.Config) { c.MaxSteps = 0 },
		"Parallelism 0":        func(c *triage.Config) { c.Parallelism = 0 },
		"ToolTimeout 0":        func(c *triage.Config) { c.ToolTimeout = 0 },
		"MaxResultBytes 100":   func(c *triage.Config) { c.MaxResultBytes = 100 },
	}
	for name, mut := range bad {
		c := config(srv.URL, dir, nil)
		mut(&c)
		res, err := triage.Run(context.Background(), c, "x")
		if err == nil || res == nil {
			t.Errorf("Run with %s = %v, %v; want a non-nil Result and an error", name, res, err)
		}
	}
	if srv.Count() != 0 {
		t.Errorf("an invalid Config still sent %d model requests", srv.Count())
	}
}

func TestVerifyHappyPath(t *testing.T) {
	dir := dataDir(t)
	srv := fakellm.StartSteps(
		fakellm.TextAndCalls("Deploys and error rate first.",
			fakellm.Call("c1", "list_deploys", args(map[string]any{"service": "billing", "limit": 2})),
			fakellm.Call("c2", "query_metrics", args(map[string]any{"service": "billing", "metric": "error_rate", "last_n": 3}))),
		fakellm.Calls(fakellm.Call("c3", "read_log", args(map[string]any{"service": "billing", "start_line": 59, "max_lines": 3})),
			fakellm.Call("c4", "list_deploys", `{}`)),
		fakellm.Calls(final("c5")),
	)
	defer srv.Close()
	var tr bytes.Buffer
	task := "billing invoices are failing since 09:00. Find out why."
	res, err := triage.Run(context.Background(), config(srv.URL, dir, &tr), task)
	if err != nil {
		t.Fatalf("Run = %v; want success", err)
	}
	want := triage.Answer{Service: "billing", Severity: "sev2", RootCause: goodAnswer["root_cause"].(string),
		Evidence: goodAnswer["evidence"].([]string), NextSteps: goodAnswer["next_steps"].([]string)}
	if res.Answer == nil || res.Answer.Service != want.Service || res.Answer.Severity != want.Severity ||
		res.Answer.RootCause != want.RootCause || !slices.Equal(res.Answer.Evidence, want.Evidence) || !slices.Equal(res.Answer.NextSteps, want.NextSteps) {
		t.Errorf("Answer = %+v; want the final_answer arguments %+v", res.Answer, want)
	}
	if res.Steps != 3 {
		t.Errorf("Steps = %d; want 3 model turns", res.Steps)
	}
	reqs := srv.Requests()
	if len(reqs) != 3 {
		t.Fatalf("model received %d requests; want 3", len(reqs))
	}
	first := reqs[0]
	var sawTask bool
	for _, m := range first.Messages {
		if m.Role == "user" && strings.Contains(m.Content, task) {
			sawTask = true
		}
	}
	if !sawTask {
		t.Errorf("the first request has no user message containing the task")
	}
	if got, want := offered(first), []string{"final_answer", "list_deploys", "propose_rollback", "query_metrics", "read_log"}; !slices.Equal(got, want) {
		t.Errorf("tools offered = %v; want %v", got, want)
	}
	for _, td := range first.Tools {
		var s map[string]any
		if json.Unmarshal(td.Parameters, &s) != nil || s["type"] != "object" || td.Description == "" {
			t.Errorf("tool %s: want a description and parameters with type object, got %q / %s", td.Name, td.Description, td.Parameters)
		}
	}

	tm := toolMsgs(reqs[1])
	if len(tm) != 2 || tm[0].ToolCallID != "c1" || tm[1].ToolCallID != "c2" || tm[0].IsError || tm[1].IsError {
		t.Fatalf("second request ends with tool messages %+v; want results for c1 then c2", tm)
	}
	var deps []map[string]any
	if err := json.Unmarshal([]byte(tm[0].Content), &deps); err != nil || len(deps) != 2 || deps[0]["version"] != "b-7.2.0" || deps[1]["version"] != "b-7.1.0" {
		t.Errorf("list_deploys(billing, limit 2) = %s; want a JSON array of billing's 2 newest deploys, newest first (b-7.2.0, b-7.1.0)", tm[0].Content)
	}
	var pts []map[string]any
	if err := json.Unmarshal([]byte(tm[1].Content), &pts); err != nil || len(pts) != 3 || pts[2]["t"] != "2026-11-20T09:19:00Z" || pts[0]["t"] != "2026-11-20T09:17:00Z" {
		t.Errorf("query_metrics(billing, error_rate, last_n 3) = %s; want the last 3 {t, v} points, oldest first", tm[1].Content)
	}
	tm = toolMsgs(reqs[2])
	if len(tm) != 2 || tm[0].ToolCallID != "c3" || tm[1].ToolCallID != "c4" {
		t.Fatalf("third request ends with tool messages %+v; want results for c3, c4", tm)
	}
	lines := strings.Split(tm[0].Content, "\n")
	if len(lines) != 4 || lines[0] != "lines 59-61 of 120" || !strings.HasSuffix(lines[2], "ERROR billing invoice batch 60 failed: ledger timeout after 5000ms") {
		t.Errorf("read_log(billing, 59, 3) = %q; want the header \"lines 59-61 of 120\" then those 3 lines verbatim", tm[0].Content)
	}
	if err := json.Unmarshal([]byte(tm[1].Content), &deps); err != nil || len(deps) != 5 || deps[0]["version"] != "b-7.2.0" || deps[4]["version"] != "b-7.0.0" {
		t.Errorf("list_deploys({}) = %s; want all services, newest first, default limit 5", tm[1].Content)
	}
	// History: the assistant messages are kept exactly as received, before their results.
	r2 := reqs[1].Messages
	a := r2[len(r2)-3]
	if a.Role != "assistant" || a.Content != "Deploys and error rate first." || len(a.ToolCalls) != 2 {
		t.Errorf("the assistant reply was not appended unchanged before its tool results: %+v", a)
	}
	if len(res.Messages) < 9 {
		t.Errorf("Result.Messages has %d messages; want the whole conversation", len(res.Messages))
	}

	tl := parseTrace(t, &tr)
	models, tools, ends := ofType(tl, "model"), ofType(tl, "tool"), ofType(tl, "end")
	if len(models) != 3 || models[0].Step != 1 || models[2].Step != 3 || models[0].InputTokens == 0 {
		t.Errorf("trace has %d model lines %+v; want one per model call, steps 1-3, with token usage", len(models), models)
	}
	var names []string
	for _, l := range tools {
		names = append(names, l.Tool)
		if l.CallID == "" || l.OK == nil || l.Step == 0 {
			t.Errorf("trace tool line %+v: want step, tool, call_id, latency_ms and ok", l)
		}
	}
	sort.Strings(names)
	if !slices.Equal(names, []string{"final_answer", "list_deploys", "list_deploys", "query_metrics", "read_log"}) {
		t.Errorf("trace tool lines are for %v; want one per call (final_answer included)", names)
	}
	if len(ends) != 1 || ends[0].StopReason != "answer" || tl[len(tl)-1].Type != "end" {
		t.Errorf("trace end lines %+v; want exactly one, last, with stop_reason answer", ends)
	}
}

func TestVerifyStepBudget(t *testing.T) {
	srv := fakellm.Start(func(n int, _ fakellm.Request) fakellm.Step {
		return fakellm.Calls(fakellm.Call(fmt.Sprintf("loop-%d", n), "list_deploys", `{"limit":1}`))
	})
	defer srv.Close()
	var tr bytes.Buffer
	c := config(srv.URL, dataDir(t), &tr)
	c.MaxSteps = 4
	res, err := triage.Run(context.Background(), c, "x")
	if !errors.Is(err, triage.ErrMaxSteps) || res == nil {
		t.Fatalf("Run against a model that never answers = %v, %v; want a Result and ErrMaxSteps", res, err)
	}
	if srv.Count() != 4 || res.Steps != 4 {
		t.Errorf("made %d model calls (Steps %d) with MaxSteps 4; want exactly 4", srv.Count(), res.Steps)
	}
	if res.Answer != nil {
		t.Errorf("Answer = %+v; want nil", res.Answer)
	}
	tl := parseTrace(t, &tr)
	if e := ofType(tl, "end"); len(e) != 1 || e[0].StopReason != "max_steps" {
		t.Errorf("trace end lines %+v; want stop_reason max_steps", e)
	}
}

func TestVerifyToolErrorsGoBackToTheModel(t *testing.T) {
	srv := fakellm.StartSteps(
		fakellm.Calls(
			fakellm.Call("e1", "restart_pod", `{"pod":"billing-0"}`),
			fakellm.Call("e2", "read_log", `{"service": "billing"`),
			fakellm.Call("e3", "read_log", `{}`),
			fakellm.Call("e4", "query_metrics", `{"service":"billing","metric":"cpu"}`),
			fakellm.Call("e5", "read_log", `{"service":"../secret.txt#"}`),
			fakellm.Call("e6", "read_log", `{"service":"payroll"}`),
			fakellm.Call("e7", "read_log", `{"service":"billing","max_lines":500}`),
			fakellm.Call("e8", "read_log", `{"service":"billing","start_line":121}`),
			fakellm.Call("e9", "list_deploys", `{"service":"billing","verbose":true}`),
		),
		fakellm.Calls(final("f")),
	)
	defer srv.Close()
	var tr bytes.Buffer
	res, err := triage.Run(context.Background(), config(srv.URL, dataDir(t), &tr), "x")
	if err != nil || res.Answer == nil {
		t.Fatalf("Run = %v; bad tool calls must not end the run", err)
	}
	reqs := srv.Requests()
	if len(reqs) != 2 {
		t.Fatalf("model received %d requests; want 2", len(reqs))
	}
	tm := toolMsgs(reqs[1])
	if len(tm) != 9 {
		t.Fatalf("got %d tool messages for 9 calls; every call gets exactly one", len(tm))
	}
	expect := []struct {
		id   string
		must []string
		what string
	}{
		{"e1", []string{"unknown tool", "read_log", "final_answer"}, "an unknown tool: say so and list the available tools"},
		{"e2", []string{"invalid arguments"}, "arguments that are not JSON"},
		{"e3", []string{"service"}, "a missing required argument: name it"},
		{"e4", []string{"metric"}, "a value not in the enum: name the field"},
		{"e5", nil, "a service name that is a path"},
		{"e6", []string{"unknown service", "billing", "catalog", "ledger"}, "an unknown service: list the known ones"},
		{"e7", []string{"max_lines"}, "max_lines above its maximum (200)"},
		{"e8", []string{"past the end", "120"}, "start_line past the end of the log"},
		{"e9", []string{"verbose"}, "an argument the schema doesn't allow"},
	}
	for i, e := range expect {
		m := tm[i]
		if m.ToolCallID != e.id || !m.IsError {
			t.Errorf("tool message %d = %+v; want an error result for %s (%s)", i, m, e.id, e.what)
			continue
		}
		for _, s := range e.must {
			if !strings.Contains(m.Content, s) {
				t.Errorf("result for %s (%s) = %q; want it to mention %q", e.id, e.what, m.Content, s)
			}
		}
	}
	if strings.Contains(tm[4].Content, "root:x") {
		t.Errorf("read_log with a path in the service name read a file outside logs/: %q", tm[4].Content)
	}
	bad := 0
	for _, l := range ofType(parseTrace(t, &tr), "tool") {
		if l.OK != nil && !*l.OK {
			bad++
			if l.Error == "" {
				t.Errorf("trace line %+v has ok false but no error", l)
			}
		}
	}
	if bad != 9 {
		t.Errorf("trace has %d tool lines with ok false; want 9", bad)
	}
}

func TestVerifyAllowlist(t *testing.T) {
	var probes, approvals atomic.Int32
	srv := fakellm.StartSteps(
		fakellm.Calls(
			fakellm.Call("a1", "query_metrics", `{"service":"billing","metric":"rps"}`),
			fakellm.Call("a2", "propose_rollback", `{"service":"billing","to_version":"b-7.1.0","reason":"errors"}`),
			fakellm.Call("a3", "probe", `{}`),
			fakellm.Call("a4", "list_deploys", `{"limit":1}`),
		),
		fakellm.Calls(final("f")),
	)
	defer srv.Close()
	c := config(srv.URL, dataDir(t), nil)
	c.Allowed = []string{"read_log", "list_deploys"}
	c.Approve = func(context.Context, triage.Proposal) bool { approvals.Add(1); return true }
	c.ExtraTools = []triage.Tool{{Name: "probe", Description: "test probe", Parameters: json.RawMessage(`{"type":"object"}`), ReadOnly: true,
		Run: func(context.Context, json.RawMessage) (string, error) { probes.Add(1); return "probed", nil }}}
	res, err := triage.Run(context.Background(), c, "x")
	if err != nil {
		t.Fatalf("Run = %v", err)
	}
	if got := offered(srv.Requests()[0]); !slices.Equal(got, []string{"final_answer", "list_deploys", "read_log"}) {
		t.Errorf("with Allowed [read_log list_deploys], tools offered = %v; want only those plus final_answer", got)
	}
	tm := toolMsgs(srv.Requests()[1])
	if len(tm) != 4 {
		t.Fatalf("got %d tool messages for 4 calls", len(tm))
	}
	for i := 0; i < 3; i++ {
		if !tm[i].IsError || !strings.Contains(tm[i].Content, "not allowed") {
			t.Errorf("result for %s = %+v; want an error saying the tool is not allowed", tm[i].ToolCallID, tm[i])
		}
	}
	if tm[3].IsError {
		t.Errorf("list_deploys is allowed but returned an error: %q", tm[3].Content)
	}
	if probes.Load() != 0 || approvals.Load() != 0 || len(res.Proposals) != 0 {
		t.Errorf("tools outside the allowlist ran (probe %d, approver %d, proposals %d); a disallowed call must never execute", probes.Load(), approvals.Load(), len(res.Proposals))
	}
}

func TestVerifyApproval(t *testing.T) {
	rb := func(id, v string) fakellm.ToolCall {
		return fakellm.Call(id, "propose_rollback", args(map[string]string{"service": "billing", "to_version": v, "reason": "batch failures since b-7.2.0"}))
	}
	srv := fakellm.StartSteps(fakellm.Calls(rb("r1", "b-7.1.0")), fakellm.Calls(rb("r2", "b-7.1.0")), fakellm.Calls(rb("r3", "b-9.9.9")), fakellm.Calls(final("f")))
	defer srv.Close()
	var seen []triage.Proposal
	var mu sync.Mutex
	c := config(srv.URL, dataDir(t), nil)
	c.Approve = func(_ context.Context, p triage.Proposal) bool {
		mu.Lock()
		defer mu.Unlock()
		seen = append(seen, p)
		return len(seen) == 2
	}
	res, err := triage.Run(context.Background(), c, "x")
	if err != nil {
		t.Fatalf("Run = %v", err)
	}
	want := triage.Proposal{Service: "billing", ToVersion: "b-7.1.0", Reason: "batch failures since b-7.2.0"}
	if len(seen) != 2 || seen[0] != want || seen[1] != want {
		t.Errorf("Approve was called with %+v; want exactly twice with %+v (an unknown version is refused before asking a human)", seen, want)
	}
	if len(res.Proposals) != 1 || res.Proposals[0] != want {
		t.Errorf("Result.Proposals = %+v; want only the approved proposal", res.Proposals)
	}
	reqs := srv.Requests()
	if m := toolMsgs(reqs[1]); len(m) != 1 || !m[0].IsError || !strings.Contains(m[0].Content, "not approved") {
		t.Errorf("result of a denied rollback = %+v; want an error saying it was not approved", m)
	}
	if m := toolMsgs(reqs[2]); len(m) != 1 || m[0].IsError {
		t.Errorf("result of an approved rollback = %+v; want a normal result", m)
	}
	if m := toolMsgs(reqs[3]); len(m) != 1 || !m[0].IsError {
		t.Errorf("result of a rollback to a version billing never ran = %+v; want an error", m)
	}

	srv2 := fakellm.StartSteps(fakellm.Calls(rb("r1", "b-7.1.0")), fakellm.Calls(final("f")))
	defer srv2.Close()
	res, err = triage.Run(context.Background(), config(srv2.URL, dataDir(t), nil), "x")
	if err != nil || len(res.Proposals) != 0 {
		t.Errorf("with a nil Approve, Run = %v and %d proposals; want every rollback refused", err, len(res.Proposals))
	}
	if m := toolMsgs(srv2.Requests()[1]); len(m) != 1 || !m[0].IsError {
		t.Errorf("with a nil Approve, the rollback result = %+v; want an error", m)
	}
}

func TestVerifyParallelAndBarriers(t *testing.T) {
	var mu sync.Mutex
	inflight, maxIn := 0, 0
	var log []string
	mutateSaw := -1
	probe := triage.Tool{Name: "probe", Description: "slow read-only probe", ReadOnly: true,
		Parameters: json.RawMessage(`{"type":"object","properties":{"n":{"type":"integer"}},"required":["n"]}`),
		Run: func(ctx context.Context, raw json.RawMessage) (string, error) {
			var a struct{ N int }
			json.Unmarshal(raw, &a)
			mu.Lock()
			inflight++
			maxIn = max(maxIn, inflight)
			log = append(log, fmt.Sprintf("start %d", a.N))
			mu.Unlock()
			time.Sleep(150 * time.Millisecond)
			mu.Lock()
			inflight--
			log = append(log, fmt.Sprintf("end %d", a.N))
			mu.Unlock()
			return fmt.Sprintf("probe %d done", a.N), nil
		}}
	mutate := triage.Tool{Name: "mutate", Description: "has side effects", Parameters: json.RawMessage(`{"type":"object"}`),
		Run: func(ctx context.Context, raw json.RawMessage) (string, error) {
			mu.Lock()
			mutateSaw = inflight
			log = append(log, "start mutate")
			mu.Unlock()
			time.Sleep(50 * time.Millisecond)
			mu.Lock()
			log = append(log, "end mutate")
			mu.Unlock()
			return "mutated", nil
		}}
	var calls []fakellm.ToolCall
	for i := range 4 {
		calls = append(calls, fakellm.Call(fmt.Sprintf("p%d", i), "probe", fmt.Sprintf(`{"n":%d}`, i)))
	}
	calls = append(calls, fakellm.Call("m", "mutate", `{}`))
	for i := 4; i < 6; i++ {
		calls = append(calls, fakellm.Call(fmt.Sprintf("p%d", i), "probe", fmt.Sprintf(`{"n":%d}`, i)))
	}
	srv := fakellm.StartSteps(fakellm.Calls(calls...), fakellm.Calls(final("f")))
	defer srv.Close()
	var tr bytes.Buffer
	c := config(srv.URL, dataDir(t), &tr)
	c.ExtraTools = []triage.Tool{probe, mutate}
	start := time.Now()
	if _, err := triage.Run(context.Background(), c, "x"); err != nil {
		t.Fatalf("Run = %v", err)
	}
	el := time.Since(start)
	if maxIn != 3 {
		t.Errorf("at most %d read-only calls ran at once with Parallelism 3; want exactly 3 (run them concurrently, never more than the limit)", maxIn)
	}
	if mutateSaw != 0 {
		t.Errorf("%d probe(s) were running while the non-read-only tool ran; a tool with side effects runs alone", mutateSaw)
	}
	idx := func(s string) int { return slices.Index(log, s) }
	for i := 0; i < 4; i++ {
		if idx(fmt.Sprintf("end %d", i)) > idx("start mutate") {
			t.Errorf("probe %d (before mutate in the reply) finished after mutate started; order: %v", i, log)
		}
	}
	for i := 4; i < 6; i++ {
		if idx(fmt.Sprintf("start %d", i)) < idx("end mutate") {
			t.Errorf("probe %d (after mutate in the reply) started before mutate finished; order: %v", i, log)
		}
	}
	if el > 800*time.Millisecond {
		t.Errorf("the reply took %v; with Parallelism 3 it should take about 500ms (sequential would be 950ms)", el.Round(time.Millisecond))
	}
	tm := toolMsgs(srv.Requests()[1])
	if len(tm) != 7 {
		t.Fatalf("got %d tool messages for 7 calls", len(tm))
	}
	for i, m := range tm {
		if m.ToolCallID != calls[i].ID {
			t.Errorf("tool message %d answers %s; results must be in the order of the calls (%s)", i, m.ToolCallID, calls[i].ID)
		}
	}
	if tm[0].Content != "probe 0 done" || tm[4].Content != "mutated" || tm[6].Content != "probe 5 done" {
		t.Errorf("tool results were mixed up: %q, %q, %q", tm[0].Content, tm[4].Content, tm[6].Content)
	}
	for _, l := range ofType(parseTrace(t, &tr), "tool") {
		if l.Tool == "probe" && (l.LatencyMS < 140 || l.LatencyMS > 1000) {
			t.Errorf("trace latency_ms for a 150ms probe = %v; want the tool's own run time in milliseconds", l.LatencyMS)
		}
	}
}

func TestVerifyTimeoutPanicTruncation(t *testing.T) {
	slow := triage.Tool{Name: "slow", Description: "hangs", ReadOnly: true, Parameters: json.RawMessage(`{"type":"object"}`),
		Run: func(ctx context.Context, _ json.RawMessage) (string, error) {
			select {
			case <-ctx.Done():
				return "", ctx.Err()
			case <-time.After(5 * time.Second):
				return "finished anyway", nil
			}
		}}
	boom := triage.Tool{Name: "boom", Description: "panics", Parameters: json.RawMessage(`{"type":"object"}`),
		Run: func(context.Context, json.RawMessage) (string, error) { panic("index out of range [7] with length 3") }}
	big := triage.Tool{Name: "big", Description: "huge output", ReadOnly: true, Parameters: json.RawMessage(`{"type":"object"}`),
		Run: func(context.Context, json.RawMessage) (string, error) {
			return strings.Repeat("é", 3000) + strings.Repeat("x", 5000) + "END", nil
		}}
	srv := fakellm.StartSteps(fakellm.Calls(
		fakellm.Call("s", "slow", `{}`), fakellm.Call("b", "boom", `{}`), fakellm.Call("g", "big", `{}`)),
		fakellm.Calls(final("f")))
	defer srv.Close()
	c := config(srv.URL, dataDir(t), nil)
	c.ToolTimeout = 200 * time.Millisecond
	c.MaxResultBytes = 1001
	c.ExtraTools = []triage.Tool{slow, boom, big}
	start := time.Now()
	res, err := triage.Run(context.Background(), c, "x")
	if err != nil || res.Answer == nil {
		t.Fatalf("Run = %v; a slow, panicking or verbose tool must not end the run", err)
	}
	if el := time.Since(start); el > 1500*time.Millisecond {
		t.Errorf("Run took %v; a tool past its 200ms ToolTimeout must be abandoned", el.Round(time.Millisecond))
	}
	tm := toolMsgs(srv.Requests()[1])
	if len(tm) != 3 {
		t.Fatalf("got %d tool messages for 3 calls", len(tm))
	}
	if !tm[0].IsError || !strings.Contains(tm[0].Content, "timed out") {
		t.Errorf("result of a tool past its timeout = %+v; want an error that says it timed out", tm[0])
	}
	if !tm[1].IsError || !strings.Contains(strings.ToLower(tm[1].Content), "panic") {
		t.Errorf("result of a panicking tool = %+v; want an error that says it panicked", tm[1])
	}
	g := tm[2].Content
	if tm[2].IsError || len(g) > 1001+120 || !strings.Contains(g, "truncated") || strings.Contains(g, "END") || !utf8.ValidString(g) {
		t.Errorf("result of an 11 KB tool output with MaxResultBytes 1001: %d bytes, valid UTF-8 %v, mentions truncation %v; want at most MaxResultBytes of output (cut on a character boundary) plus a short note saying it was truncated", len(g), utf8.ValidString(g), strings.Contains(g, "truncated"))
	}
}

func TestVerifyFinalAnswer(t *testing.T) {
	var after atomic.Int32
	bad := map[string]any{"service": "billing", "severity": "high", "root_cause": "x", "evidence": []string{"y"}, "next_steps": []string{}}
	srv := fakellm.StartSteps(
		fakellm.Calls(fakellm.Call("f1", "final_answer", args(bad))),
		fakellm.Calls(fakellm.Call("f2", "final_answer", `{"service":"billing","severity":"sev3","root_cause":"x","evidence":[],"next_steps":[]}`)),
		fakellm.Calls(final("f3"), fakellm.Call("late", "counter", `{}`)),
	)
	defer srv.Close()
	c := config(srv.URL, dataDir(t), nil)
	c.ExtraTools = []triage.Tool{{Name: "counter", Description: "counts", ReadOnly: true, Parameters: json.RawMessage(`{"type":"object"}`),
		Run: func(context.Context, json.RawMessage) (string, error) { after.Add(1); return "", nil }}}
	res, err := triage.Run(context.Background(), c, "x")
	if err != nil || res.Answer == nil || res.Answer.Severity != "sev2" || res.Steps != 3 {
		t.Fatalf("Run = %+v, %v; want the third, valid final answer after 3 steps", res, err)
	}
	reqs := srv.Requests()
	if m := toolMsgs(reqs[1]); len(m) != 1 || !m[0].IsError || !strings.Contains(m[0].Content, "severity") {
		t.Errorf("result of final_answer with severity \"high\" = %+v; want an error naming severity", m)
	}
	if m := toolMsgs(reqs[2]); len(m) != 1 || !m[0].IsError || !strings.Contains(m[0].Content, "evidence") {
		t.Errorf("result of final_answer with no evidence = %+v; want an error naming evidence", m)
	}
	if after.Load() != 0 {
		t.Errorf("a call after an accepted final_answer in the same reply was run; the run ends at the answer")
	}
}

func TestVerifyNudgeOnce(t *testing.T) {
	srv := fakellm.StartSteps(fakellm.Text("It's probably the deploy."), fakellm.Calls(final("f")))
	res, err := triage.Run(context.Background(), config(srv.URL, dataDir(t), nil), "x")
	if err != nil || res.Answer == nil {
		t.Errorf("Run after one prose reply = %v; want one nudge, then the answer", err)
	}
	if reqs := srv.Requests(); len(reqs) == 2 {
		m := reqs[1].Messages
		if len(m) < 2 || m[len(m)-2].Role != "assistant" || m[len(m)-2].Content != "It's probably the deploy." || m[len(m)-1].Role != "user" {
			t.Errorf("the request after a prose reply ends with %+v; want the prose as an assistant message, then a user message asking for final_answer", m[max(0, len(m)-2):])
		}
	}
	srv.Close()

	srv = fakellm.StartSteps(fakellm.Text("It's the deploy."), fakellm.Text("Really, it's the deploy."), fakellm.Calls(final("f")))
	defer srv.Close()
	res, err = triage.Run(context.Background(), config(srv.URL, dataDir(t), nil), "x")
	if !errors.Is(err, triage.ErrNoAnswer) || res == nil || srv.Count() != 2 {
		t.Errorf("Run after two prose replies = %v (%d requests); want ErrNoAnswer after the second", err, srv.Count())
	}
}

func TestVerifyModelFailures(t *testing.T) {
	srv := fakellm.StartSteps(fakellm.RateLimited(1), fakellm.Fail(503, "overloaded", "busy"), fakellm.Calls(final("f")))
	res, err := triage.Run(context.Background(), config(srv.URL, dataDir(t), nil), "x")
	if err != nil || res.Answer == nil || res.Steps != 1 {
		t.Errorf("Run through a 429 (Retry-After 1) and a 503 = %+v, %v; want the answer, with Steps 1 (retries are not turns)", res, err)
	}
	if g := srv.Recorded(); len(g) == 3 && g[1].Time.Sub(g[0].Time) < 990*time.Millisecond {
		t.Errorf("retried %v after a 429 with Retry-After: 1", g[1].Time.Sub(g[0].Time))
	}
	srv.Close()

	srv = fakellm.Start(fakellm.Loop(fakellm.Fail(400, "invalid_request", "bad")))
	start := time.Now()
	res, err = triage.Run(context.Background(), config(srv.URL, dataDir(t), nil), "x")
	if err == nil || res == nil || srv.Count() != 1 || time.Since(start) > time.Second {
		t.Errorf("Run against a 400 = %v (%d requests); want an error at once, not retried", err, srv.Count())
	}
	srv.Close()

	srv = fakellm.StartSteps(fakellm.Refusal("I can't help with production systems."))
	res, err = triage.Run(context.Background(), config(srv.URL, dataDir(t), nil), "x")
	if err == nil || res == nil || res.Answer != nil {
		t.Errorf("Run when the model refuses = %+v, %v; want an error (a refusal is not an answer)", res, err)
	}
	srv.Close()

	srv = fakellm.StartSteps(fakellm.Hang(5 * time.Second))
	defer srv.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 200*time.Millisecond)
	defer cancel()
	start = time.Now()
	res, err = triage.Run(ctx, config(srv.URL, dataDir(t), nil), "x")
	if !errors.Is(err, context.DeadlineExceeded) || res == nil || time.Since(start) > 700*time.Millisecond {
		t.Errorf("Run with a 200ms deadline against a hung model = %v after %v; want context.DeadlineExceeded promptly", err, time.Since(start).Round(time.Millisecond))
	}
}
GO

RACE=()
cc=$(go env CC); cc=${cc%% *}
if [ "$(go env CGO_ENABLED)" = 1 ] && command -v "${cc:-gcc}" >/dev/null 2>&1; then
    RACE=(-race)
else
    info "no cgo/C compiler: running without the race detector"
fi
info "go test ${RACE[*]} (your tests, the starter's test, and the hidden tests; about 20 seconds)"
if ! go test "${RACE[@]}" -count=1 -timeout 180s ./... >"$T/.out" 2>&1; then
    if grep -qE '^panic: |^fatal error: ' "$T/.out"; then
        grep -m1 -A15 -E '^panic: |^fatal error: ' "$T/.out" | sed 's/^/    /' >&2
        fail "the package crashed under test (see above). A stub that still panics(\"not implemented\") does this too."
    fi
    grep -E '^(\s+\S+\.go:[0-9]+:|--- FAIL|FAIL|WARNING: DATA RACE)' "$T/.out" | head -n 40 | sed 's/^/    /' >&2
    fail "go test fails (hidden tests are named TestVerify*)."
fi

pass "the agent dispatches tools correctly, feeds errors back, stays inside its allowlist and budget, and traces every step."
