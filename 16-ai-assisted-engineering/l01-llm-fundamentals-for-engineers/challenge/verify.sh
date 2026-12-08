#!/usr/bin/env bash
# Grades the llmclient package in work/. Everything runs offline on a temporary copy, so
# your files are never changed:
#   1. the starter's llmclient_test.go and the shared fake model (internal/fakellm) are
#      put back, so editing them doesn't help
#   2. the module must build, gofmt -l must list nothing, and go vet must be clean
#   3. hidden tests, written below as an external test package (llmclient_test), drive
#      the fake model through every scenario in the README: 429 with Retry-After, 5xx,
#      errors inside a 200, bodies that aren't JSON, attempts that hang, caller
#      cancellation, truncation and refusals, streams that are split oddly, break
#      halfway or carry an error, and structured output that needs repairing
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
cp "$DRILL_DIR/starter/llmclient_test.go" "$T/"
cd "$T"
show() { sed 's/^/    /' "$1" | head -n "${2:-30}" >&2; }

info "go build, gofmt, go vet"
go build ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "the module does not build."; }
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')(run gofmt -w)"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }

cat > "$T/zz_verify_test.go" <<'GO'
package llmclient_test

// Hidden tests for the l01 challenge. verify.sh copies this file into a temporary copy
// of work/ as zz_verify_test.go. They use only the exported API and the fake model.

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"example.com/llmclient"
	"example.com/llmclient/internal/fakellm"
)

func cfg(url string) llmclient.Config {
	return llmclient.Config{
		BaseURL: url, Model: "fake-1", MaxAttempts: 4,
		BaseDelay: 20 * time.Millisecond, MaxDelay: 80 * time.Millisecond,
		MaxRetryAfter: 3 * time.Second, AttemptTimeout: time.Second,
	}
}

func client(t *testing.T, c llmclient.Config) *llmclient.Client {
	t.Helper()
	cl, err := llmclient.New(c)
	if err != nil {
		t.Fatalf("New(%+v) = %v; want a client", c, err)
	}
	return cl
}

func ask(s string) llmclient.Request {
	return llmclient.Request{Messages: []llmclient.Message{{Role: "user", Content: s}}}
}

func gaps(srv *fakellm.Server) []time.Duration {
	recs := srv.Recorded()
	var out []time.Duration
	for i := 1; i < len(recs); i++ {
		out = append(out, recs[i].Time.Sub(recs[i-1].Time))
	}
	return out
}

func TestVerifyNew(t *testing.T) {
	good := cfg("http://127.0.0.1:1")
	if _, err := llmclient.New(good); err != nil {
		t.Fatalf("New with a valid config = %v", err)
	}
	bad := map[string]func(*llmclient.Config){
		"empty BaseURL":       func(c *llmclient.Config) { c.BaseURL = "" },
		"relative BaseURL":    func(c *llmclient.Config) { c.BaseURL = "localhost:8099" },
		"MaxAttempts 0":       func(c *llmclient.Config) { c.MaxAttempts = 0 },
		"BaseDelay 0":         func(c *llmclient.Config) { c.BaseDelay = 0 },
		"MaxDelay < BaseDelay": func(c *llmclient.Config) { c.MaxDelay = c.BaseDelay / 2 },
		"MaxRetryAfter 0":     func(c *llmclient.Config) { c.MaxRetryAfter = 0 },
		"AttemptTimeout 0":    func(c *llmclient.Config) { c.AttemptTimeout = 0 },
	}
	for name, mut := range bad {
		c := good
		mut(&c)
		if _, err := llmclient.New(c); err == nil {
			t.Errorf("New with %s = nil error; want an error", name)
		}
	}
}

func TestVerifyGenerateBasics(t *testing.T) {
	srv := fakellm.StartSteps(fakellm.Text("pong"), fakellm.Text("second"))
	defer srv.Close()
	cl := client(t, cfg(srv.URL))
	temp := 0.0
	req := llmclient.Request{
		Messages: []llmclient.Message{{Role: "system", Content: "You are terse."}, {Role: "user", Content: "ping"}},
		Tools: []llmclient.ToolDef{{Name: "list_deploys", Description: "recent deploys", Parameters: json.RawMessage(`{"type":"object","properties":{}}`)}},
		Temperature: &temp, MaxTokens: 64,
	}
	rep, err := cl.Generate(context.Background(), req)
	if err != nil {
		t.Fatalf("Generate = %v", err)
	}
	if rep.Message.Content != "pong" || rep.FinishReason != "stop" || rep.Usage.OutputTokens == 0 {
		t.Errorf("reply = %+v; want content pong, finish_reason stop and usage filled in", rep)
	}
	got := srv.Requests()
	if len(got) != 1 {
		t.Fatalf("server received %d requests; want 1", len(got))
	}
	r := got[0]
	if r.Model != "fake-1" {
		t.Errorf("request model = %q; an empty Request.Model must be filled from Config.Model", r.Model)
	}
	if r.Stream {
		t.Errorf("Generate sent stream: true")
	}
	if len(r.Messages) != 2 || r.Messages[1].Content != "ping" || len(r.Tools) != 1 || r.Tools[0].Name != "list_deploys" || r.Temperature == nil || *r.Temperature != 0 || r.MaxTokens != 64 {
		t.Errorf("request did not carry the messages, tools, temperature and max_tokens unchanged: %+v", r)
	}
	req.Model = "other-model"
	if _, err := cl.Generate(context.Background(), req); err != nil {
		t.Fatal(err)
	}
	if m := srv.Requests()[1].Model; m != "other-model" {
		t.Errorf("request model = %q; a Request.Model that is set must be kept", m)
	}
}

func TestVerifyRetryAfter(t *testing.T) {
	srv := fakellm.StartSteps(fakellm.RateLimited(1), fakellm.Text("ok"))
	defer srv.Close()
	rep, err := client(t, cfg(srv.URL)).Generate(context.Background(), ask("x"))
	if err != nil || rep.Message.Content != "ok" {
		t.Fatalf("Generate after one 429 = %v, %v; want the second reply", rep, err)
	}
	g := gaps(srv)
	if len(g) != 1 {
		t.Fatalf("server received %d requests; want 2 (one 429, one retry)", len(g)+1)
	}
	if g[0] < 990*time.Millisecond {
		t.Errorf("retried %v after a 429 with Retry-After: 1; want at least 1s", g[0].Round(time.Millisecond))
	}
	if g[0] > 2*time.Second {
		t.Errorf("retried %v after a 429 with Retry-After: 1; want soon after 1s", g[0].Round(time.Millisecond))
	}
}

func TestVerifyBackoff(t *testing.T) {
	f := fakellm.Fail(503, "overloaded", "try again")
	srv := fakellm.StartSteps(f, f, f, fakellm.Text("ok"))
	defer srv.Close()
	if _, err := client(t, cfg(srv.URL)).Generate(context.Background(), ask("x")); err != nil {
		t.Fatalf("Generate after three 503s with MaxAttempts 4 = %v; want success", err)
	}
	g := gaps(srv)
	if len(g) != 3 {
		t.Fatalf("server received %d requests; want 4", len(g)+1)
	}
	for i, d := range []time.Duration{20, 40, 80} {
		d *= time.Millisecond
		if g[i] < d/2-2*time.Millisecond || g[i] > d+60*time.Millisecond {
			t.Errorf("wait before attempt %d was %v; want between %v and %v (BaseDelay 20ms, MaxDelay 80ms)", i+2, g[i].Round(time.Millisecond), d/2, d)
		}
	}

	// Ten clients that fail at the same moment must not all retry at the same moment.
	var mu sync.Mutex
	var waits []time.Duration
	var wg sync.WaitGroup
	for range 10 {
		wg.Go(func() {
			s := fakellm.StartSteps(f, fakellm.Text("ok"))
			defer s.Close()
			c := cfg(s.URL)
			c.BaseDelay, c.MaxDelay = 200*time.Millisecond, 200*time.Millisecond
			cl, err := llmclient.New(c)
			if err != nil {
				return
			}
			if _, err := cl.Generate(context.Background(), ask("x")); err == nil {
				mu.Lock()
				waits = append(waits, gaps(s)...)
				mu.Unlock()
			}
		})
	}
	wg.Wait()
	if len(waits) != 10 {
		t.Fatalf("only %d of 10 concurrent clients succeeded after one 503", len(waits))
	}
	if spread := slices.Max(waits) - slices.Min(waits); spread < 10*time.Millisecond {
		t.Errorf("ten clients retried within %v of each other; the wait needs random jitter (between d/2 and d)", spread)
	}
}

func TestVerifyExhausted(t *testing.T) {
	srv := fakellm.Start(fakellm.Loop(fakellm.Fail(503, "overloaded", "busy")))
	defer srv.Close()
	c := cfg(srv.URL)
	c.MaxAttempts = 3
	_, err := client(t, c).Generate(context.Background(), ask("x"))
	var ae *llmclient.APIError
	if !errors.As(err, &ae) || ae.Status != 503 || ae.Type != "overloaded" || !ae.Retryable() {
		t.Fatalf("Generate against a server that always returns 503 = %v; want an *APIError with Status 503, Type overloaded", err)
	}
	if n := srv.Count(); n != 3 {
		t.Errorf("server received %d requests with MaxAttempts 3; want 3", n)
	}
}

func TestVerifyPermanentErrors(t *testing.T) {
	for _, code := range []int{400, 401, 403, 404} {
		srv := fakellm.StartSteps(fakellm.Fail(code, "invalid_request", "no"), fakellm.Text("should not be reached"))
		_, err := client(t, cfg(srv.URL)).Generate(context.Background(), ask("x"))
		var ae *llmclient.APIError
		if !errors.As(err, &ae) || ae.Status != code || ae.Retryable() {
			t.Errorf("Generate after a %d = %v; want a non-retryable *APIError with that status", code, err)
		}
		if n := srv.Count(); n != 1 {
			t.Errorf("a %d was retried (%d requests); a client error never gets better by sending it again", code, n)
		}
		srv.Close()
	}
	for _, code := range []int{408, 429, 500, 502, 503, 504} {
		if !(&llmclient.APIError{Status: code}).Retryable() {
			t.Errorf("APIError{Status: %d}.Retryable() = false; want true", code)
		}
	}
	// The API itself rejects a conversation with a tool call that has no result.
	srv := fakellm.StartSteps(fakellm.Text("unreachable"))
	defer srv.Close()
	bad := llmclient.Request{Messages: []llmclient.Message{
		{Role: "user", Content: "x"},
		{Role: "assistant", ToolCalls: []llmclient.ToolCall{{ID: "c1", Name: "t", Arguments: "{}"}}},
		{Role: "user", Content: "y"},
	}}
	_, err := client(t, cfg(srv.URL)).Generate(context.Background(), bad)
	var ae *llmclient.APIError
	if !errors.As(err, &ae) || ae.Status != 400 || !strings.Contains(ae.Message, "c1") {
		t.Errorf("Generate with an unanswered tool call = %v; want *APIError 400 carrying the server's message", err)
	}
	if n := srv.Count(); n != 1 {
		t.Errorf("a 400 from the API was sent %d times; want once", n)
	}
	if !strings.Contains(err.Error(), "400") {
		t.Errorf("error text %q does not mention the status", err.Error())
	}
}

func TestVerifyRetryAfterTooLong(t *testing.T) {
	srv := fakellm.StartSteps(fakellm.RateLimited(30), fakellm.Text("too late"))
	defer srv.Close()
	start := time.Now()
	_, err := client(t, cfg(srv.URL)).Generate(context.Background(), ask("x"))
	var ae *llmclient.APIError
	if !errors.As(err, &ae) || ae.Status != 429 || ae.RetryAfter != 30*time.Second {
		t.Fatalf("Generate after a 429 asking for 30s (MaxRetryAfter 3s) = %v; want the *APIError with RetryAfter 30s", err)
	}
	if el := time.Since(start); el > 500*time.Millisecond {
		t.Errorf("took %v; a Retry-After above MaxRetryAfter must end retries at once", el.Round(time.Millisecond))
	}
	if n := srv.Count(); n != 1 {
		t.Errorf("server received %d requests; want 1", n)
	}
}

func TestVerifyErrorInside200(t *testing.T) {
	in200 := fakellm.Step{Status: 200, Error: &fakellm.ErrorDetail{Type: "upstream_error", Message: "the model failed mid-request"}}
	srv := fakellm.StartSteps(in200, fakellm.Text("ok"))
	rep, err := client(t, cfg(srv.URL)).Generate(context.Background(), ask("x"))
	if err != nil || rep.Message.Content != "ok" || srv.Count() != 2 {
		t.Errorf("Generate after a 200 carrying an error object = %v, %v (%d requests); want it retried and the second reply", rep, err, srv.Count())
	}
	srv.Close()

	srv = fakellm.Start(fakellm.Loop(in200))
	defer srv.Close()
	c := cfg(srv.URL)
	c.MaxAttempts = 2
	_, err = client(t, c).Generate(context.Background(), ask("x"))
	var ae *llmclient.APIError
	if !errors.As(err, &ae) || ae.Status != 502 || ae.Type != "upstream_error" {
		t.Errorf("Generate when every 200 carries an error = %v; want *APIError Status 502, Type upstream_error", err)
	}
}

func TestVerifyMalformedBody(t *testing.T) {
	srv := fakellm.StartSteps(fakellm.Raw(`{"id": "gen-1", "message": {"role": "assis`), fakellm.Text("ok"))
	rep, err := client(t, cfg(srv.URL)).Generate(context.Background(), ask("x"))
	if err != nil || rep.Message.Content != "ok" || srv.Count() != 2 {
		t.Errorf("Generate after a truncated JSON body = %v, %v (%d requests); want it retried", rep, err, srv.Count())
	}
	srv.Close()

	srv = fakellm.Start(fakellm.Loop(fakellm.Raw("<html>bad gateway</html>")))
	defer srv.Close()
	c := cfg(srv.URL)
	c.MaxAttempts = 2
	_, err = client(t, c).Generate(context.Background(), ask("x"))
	if !errors.Is(err, llmclient.ErrBadResponse) || srv.Count() != 2 {
		t.Errorf("Generate when every body is HTML = %v (%d requests); want ErrBadResponse after 2 attempts", err, srv.Count())
	}
}

func TestVerifyAttemptTimeout(t *testing.T) {
	srv := fakellm.StartSteps(fakellm.Hang(3*time.Second), fakellm.Text("ok"))
	c := cfg(srv.URL)
	c.AttemptTimeout = 200 * time.Millisecond
	start := time.Now()
	rep, err := client(t, c).Generate(context.Background(), ask("x"))
	if err != nil || rep.Message.Content != "ok" {
		t.Errorf("Generate when the first attempt hangs = %v, %v; want the slow attempt abandoned and retried", rep, err)
	}
	if el := time.Since(start); el > 1500*time.Millisecond {
		t.Errorf("took %v with AttemptTimeout 200ms", el.Round(time.Millisecond))
	}
	srv.Close()

	srv = fakellm.Start(fakellm.Loop(fakellm.Hang(3 * time.Second)))
	defer srv.Close()
	c = cfg(srv.URL)
	c.AttemptTimeout, c.MaxAttempts = 150*time.Millisecond, 2
	start = time.Now()
	_, err = client(t, c).Generate(context.Background(), ask("x"))
	if !errors.Is(err, llmclient.ErrAttemptTimeout) {
		t.Errorf("Generate when every attempt hangs = %v; want an error wrapping ErrAttemptTimeout", err)
	}
	if errors.Is(err, context.DeadlineExceeded) && !errors.Is(err, llmclient.ErrAttemptTimeout) {
		t.Errorf("an attempt timeout must be distinguishable from the caller's deadline")
	}
	if el := time.Since(start); el > 1500*time.Millisecond || srv.Count() != 2 {
		t.Errorf("took %v and %d requests; want 2 attempts of about 150ms", el.Round(time.Millisecond), srv.Count())
	}
}

func TestVerifyCallerContext(t *testing.T) {
	srv := fakellm.StartSteps(fakellm.RateLimited(2), fakellm.Text("too late"))
	ctx, cancel := context.WithTimeout(context.Background(), 300*time.Millisecond)
	start := time.Now()
	_, err := client(t, cfg(srv.URL)).Generate(ctx, ask("x"))
	cancel()
	if !errors.Is(err, context.DeadlineExceeded) {
		t.Errorf("Generate whose context expires while waiting out Retry-After = %v; want it to wrap context.DeadlineExceeded", err)
	}
	if el := time.Since(start); el > 450*time.Millisecond {
		t.Errorf("returned %v after start with a 300ms deadline; a wait must stop when ctx ends", el.Round(time.Millisecond))
	}
	if srv.Count() != 1 {
		t.Errorf("server received %d requests; want 1", srv.Count())
	}
	srv.Close()

	srv = fakellm.StartSteps(fakellm.Hang(3*time.Second), fakellm.Text("x"))
	defer srv.Close()
	c := cfg(srv.URL)
	c.AttemptTimeout = 5 * time.Second
	ctx, cancel = context.WithCancel(context.Background())
	time.AfterFunc(200*time.Millisecond, cancel)
	start = time.Now()
	_, err = client(t, c).Generate(ctx, ask("x"))
	if !errors.Is(err, context.Canceled) {
		t.Errorf("Generate cancelled mid-request = %v; want it to wrap context.Canceled", err)
	}
	if el := time.Since(start); el > 400*time.Millisecond {
		t.Errorf("returned %v after the start, cancelled at 200ms", el.Round(time.Millisecond))
	}
	time.Sleep(100 * time.Millisecond)
	if srv.Count() != 1 {
		t.Errorf("a cancelled call was retried (%d requests); the caller's cancel is final", srv.Count())
	}
}

func TestVerifyFinishReasons(t *testing.T) {
	filtered := fakellm.Text("[removed]")
	filtered.Reply.FinishReason = "content_filter"
	srv := fakellm.StartSteps(fakellm.Truncated("The root cause is the conn"), fakellm.Refusal("I can't help with that."), filtered)
	defer srv.Close()
	cl := client(t, cfg(srv.URL))
	rep, err := cl.Generate(context.Background(), ask("x"))
	if !errors.Is(err, llmclient.ErrTruncated) || rep == nil || rep.Message.Content != "The root cause is the conn" {
		t.Errorf("Generate on a length-limited reply = %v, %v; want the partial reply AND ErrTruncated", rep, err)
	}
	rep, err = cl.Generate(context.Background(), ask("x"))
	if !errors.Is(err, llmclient.ErrRefused) || rep == nil || rep.FinishReason != "refusal" {
		t.Errorf("Generate on a refusal = %v, %v; want the reply AND ErrRefused", rep, err)
	}
	_, err = cl.Generate(context.Background(), ask("x"))
	if !errors.Is(err, llmclient.ErrRefused) {
		t.Errorf("Generate on content_filter = %v; want ErrRefused", err)
	}
	if srv.Count() != 3 {
		t.Errorf("server received %d requests for 3 calls; truncation and refusals are not retried", srv.Count())
	}
}

func TestVerifyStream(t *testing.T) {
	text := "Error rate on checkout rose to 7.5% — after v2.14 ✓"
	calls := fakellm.TextAndCalls("Checking.", fakellm.Call("c1", "list_deploys", `{"service":"checkout","limit":3}`), fakellm.Call("c2", "read_log", `{"service":"checkout","start_line":1}`))
	srv := fakellm.StartSteps(fakellm.Text(text), calls, fakellm.RateLimited(1), fakellm.Text("after a 429"), fakellm.Truncated("partial stre"))
	defer srv.Close()
	cl := client(t, cfg(srv.URL))

	var pieces []string
	rep, err := cl.Stream(context.Background(), ask("x"), func(s string) { pieces = append(pieces, s) })
	if err != nil {
		t.Fatalf("Stream = %v", err)
	}
	if rep.Message.Content != text || strings.Join(pieces, "") != text || len(pieces) < 5 {
		t.Errorf("Stream content = %q from %d pieces %q; want %q delivered piece by piece", rep.Message.Content, len(pieces), pieces, text)
	}
	if rep.FinishReason != "stop" || rep.Usage.InputTokens == 0 || rep.Usage.OutputTokens == 0 {
		t.Errorf("Stream reply finish=%q usage=%+v; want stop and the usage from the event after the finish", rep.FinishReason, rep.Usage)
	}
	if r := srv.Requests()[0]; !r.Stream || r.Model != "fake-1" {
		t.Errorf("Stream request had stream=%v model=%q; want stream true and the model filled in", r.Stream, r.Model)
	}

	rep, err = cl.Stream(context.Background(), ask("x"), nil)
	if err != nil {
		t.Fatalf("Stream with tool calls (nil onText) = %v", err)
	}
	want := []llmclient.ToolCall{{ID: "c1", Name: "list_deploys", Arguments: `{"service":"checkout","limit":3}`}, {ID: "c2", Name: "read_log", Arguments: `{"service":"checkout","start_line":1}`}}
	if !slices.Equal(rep.Message.ToolCalls, want) || rep.Message.Content != "Checking." || rep.FinishReason != "tool_calls" {
		t.Errorf("streamed tool calls assembled as %+v (content %q, finish %q); want %+v", rep.Message.ToolCalls, rep.Message.Content, rep.FinishReason, want)
	}

	rep, err = cl.Stream(context.Background(), ask("x"), nil)
	if err != nil || rep.Message.Content != "after a 429" {
		t.Errorf("Stream after a 429 = %v, %v; a refusal before the stream starts is retried like Generate", rep, err)
	}
	rep, err = cl.Stream(context.Background(), ask("x"), nil)
	if !errors.Is(err, llmclient.ErrTruncated) || rep == nil || rep.Message.Content != "partial stre" {
		t.Errorf("Stream of a length-limited reply = %v, %v; want the reply and ErrTruncated", rep, err)
	}
}

func TestVerifyStreamEdgeCases(t *testing.T) {
	ev := fakellm.Event
	type sc = fakellm.StreamChunk
	type d = fakellm.Delta
	cases := []struct {
		name    string
		step    fakellm.Step
		content string
		usage   bool
		err     error
		apiErr  bool
	}{
		{"comments, multi-line data, CRLF and other fields", fakellm.Step{SSE: []string{
			": keep-alive\n\n",
			"data: {\"delta\":\n", "data: {\"content\":\"ab\"}}\n\n",
			"event: message\r\nid: 7\r\ndata: {\"delta\":{\"content\":\"c\"}}\r\n\r\n",
			"retry: 100\n\n",
			ev(sc{FinishReason: "stop"}), ev(sc{Usage: &fakellm.Usage{InputTokens: 3, OutputTokens: 2}}), "data: [DONE]\n\n"}},
			"abc", true, nil, false},
		{"connection dropped after the finish reason, before usage", fakellm.Step{SSE: []string{
			ev(sc{Delta: &d{Content: "done"}}), ev(sc{FinishReason: "stop"})}, Cut: true},
			"done", false, nil, false},
		{"connection dropped mid-reply", fakellm.Step{SSE: []string{
			ev(sc{Delta: &d{Content: "The error rate rose "}}), "data: {\"delta\":{\"content\":\"after the"}, Cut: true},
			"", false, llmclient.ErrIncomplete, false},
		{"stream ends cleanly but with no finish reason", fakellm.Step{SSE: []string{
			ev(sc{Delta: &d{Content: "hmm"}})}},
			"", false, llmclient.ErrIncomplete, false},
		{"error event mid-stream", fakellm.Step{SSE: []string{
			ev(sc{Delta: &d{Content: "par"}}), ev(sc{Error: &fakellm.ErrorDetail{Type: "upstream_error", Message: "provider failed"}}), "data: [DONE]\n\n"}},
			"", false, nil, true},
		{"event that is not JSON", fakellm.Step{SSE: []string{
			ev(sc{Delta: &d{Content: "x"}}), "data: {delta: oops}\n\n", ev(sc{FinishReason: "stop"}), "data: [DONE]\n\n"}},
			"", false, llmclient.ErrBadResponse, false},
	}
	for _, tc := range cases {
		srv := fakellm.StartSteps(tc.step, fakellm.Text("a retry happened"))
		rep, err := client(t, cfg(srv.URL)).Stream(context.Background(), ask("x"), nil)
		switch {
		case tc.apiErr:
			var ae *llmclient.APIError
			if !errors.As(err, &ae) || ae.Type != "upstream_error" {
				t.Errorf("%s: Stream = %v, %v; want an *APIError with the event's type", tc.name, rep, err)
			}
		case tc.err != nil:
			if !errors.Is(err, tc.err) {
				t.Errorf("%s: Stream = %v, %v; want %v", tc.name, rep, err, tc.err)
			}
		default:
			if err != nil || rep.Message.Content != tc.content || (tc.usage && rep.Usage.InputTokens != 3) {
				t.Errorf("%s: Stream = %+v, %v; want content %q", tc.name, rep, err, tc.content)
			}
		}
		if srv.Count() != 1 {
			t.Errorf("%s: %d requests; a stream that has started is never retried", tc.name, srv.Count())
		}
		srv.Close()
	}
}

func TestVerifyStreamIsIncremental(t *testing.T) {
	got := make(chan struct{}, 1)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprint(w, fakellm.Event(fakellm.StreamChunk{Delta: &fakellm.Delta{Content: "first "}}))
		w.(http.Flusher).Flush()
		select {
		case <-got:
		case <-time.After(2 * time.Second):
			fmt.Fprint(w, fakellm.Event(fakellm.StreamChunk{Delta: &fakellm.Delta{Content: "(client never saw the first piece) "}}))
		}
		fmt.Fprint(w, fakellm.Event(fakellm.StreamChunk{Delta: &fakellm.Delta{Content: "second"}}))
		fmt.Fprint(w, fakellm.Event(fakellm.StreamChunk{FinishReason: "stop"}), "data: [DONE]\n\n")
	}))
	defer srv.Close()
	rep, err := client(t, cfg(srv.URL)).Stream(context.Background(), ask("x"), func(s string) {
		select {
		case got <- struct{}{}:
		default:
		}
	})
	if err != nil || rep.Message.Content != "first second" {
		t.Errorf("Stream = %v, %v; onText must be called as each piece arrives, not after the response ends", rep, err)
	}
}

func TestVerifyValidate(t *testing.T) {
	schema := `{
	  "type": "object",
	  "properties": {
	    "service":  {"type": "string", "minLength": 1},
	    "severity": {"type": "string", "enum": ["sev1", "sev2", "sev3", "sev4"]},
	    "error_rate": {"type": "number", "minimum": 0, "maximum": 1},
	    "replicas": {"type": "integer", "minimum": 1},
	    "rollback": {"type": "boolean"},
	    "owner": {"type": ["string", "null"]},
	    "actions": {"type": "array", "minItems": 1, "maxItems": 3,
	      "items": {"type": "object", "properties": {"name": {"type": "string", "maxLength": 10}}, "required": ["name"], "additionalProperties": false}}
	  },
	  "required": ["service", "severity"],
	  "additionalProperties": false
	}`
	cases := []struct {
		doc   string
		paths []string // nil = valid
	}{
		{`{"service":"checkout","severity":"sev2"}`, nil},
		{`{"service":"checkout","severity":"sev2","error_rate":0.07,"replicas":3,"rollback":true,"owner":null,"actions":[{"name":"rollback"}]}`, nil},
		{`{"service":"checkout","severity":"sev2","replicas":3.0,"owner":"payments"}`, nil},
		{`{"service":"checkout"}`, []string{"$.severity"}},
		{`{"service":"checkout","severity":"high"}`, []string{"$.severity"}},
		{`{"service":"","severity":"sev1"}`, []string{"$.service"}},
		{`{"service":"c","severity":"sev1","error_rate":1.5}`, []string{"$.error_rate"}},
		{`{"service":"c","severity":"sev1","error_rate":"7%"}`, []string{"$.error_rate"}},
		{`{"service":"c","severity":"sev1","replicas":2.5}`, []string{"$.replicas"}},
		{`{"service":"c","severity":"sev1","replicas":0}`, []string{"$.replicas"}},
		{`{"service":"c","severity":"sev1","rollback":"yes"}`, []string{"$.rollback"}},
		{`{"service":"c","severity":"sev1","owner":7}`, []string{"$.owner"}},
		{`{"service":"c","severity":"sev1","extra":1}`, []string{"$.extra"}},
		{`{"service":"c","severity":"sev1","actions":[]}`, []string{"$.actions"}},
		{`{"service":"c","severity":"sev1","actions":[{"name":"a"},{"name":"b"},{"name":"c"},{"name":"d"}]}`, []string{"$.actions"}},
		{`{"service":"c","severity":"sev1","actions":[{"name":"ok"},{"nom":"x"}]}`, []string{"$.actions[1].name", "$.actions[1].nom"}},
		{`{"service":"c","severity":"sev1","actions":[{"name":"far-too-long-name"}]}`, []string{"$.actions[0].name"}},
		{`{"severity":"bad","service":5}`, []string{"$.severity", "$.service"}},
		{`["not","an","object"]`, []string{"$"}},
		{`{"service": "checkout", "severity": "sev2"`, []string{"$"}},
		{`Here is the JSON you asked for`, []string{"$"}},
	}
	for _, tc := range cases {
		err := llmclient.Validate([]byte(schema), []byte(tc.doc))
		if tc.paths == nil {
			if err != nil {
				t.Errorf("Validate(%s) = %v; want valid", tc.doc, err)
			}
			continue
		}
		var se *llmclient.SchemaError
		if !errors.As(err, &se) {
			t.Errorf("Validate(%s) = %v; want a *SchemaError", tc.doc, err)
			continue
		}
		var got []string
		for _, p := range se.Problems {
			got = append(got, p.Path)
			if p.Msg == "" {
				t.Errorf("Validate(%s): problem at %s has an empty Msg", tc.doc, p.Path)
			}
		}
		for _, want := range tc.paths {
			if !slices.Contains(got, want) {
				t.Errorf("Validate(%s) problems at %v; want one at %s", tc.doc, got, want)
			}
		}
		if len(got) != len(tc.paths) {
			t.Errorf("Validate(%s) found %d problems at %v; want exactly %d, at %v", tc.doc, len(got), got, len(tc.paths), tc.paths)
		}
		if se.Error() == "" || !strings.Contains(se.Error(), tc.paths[0]) {
			t.Errorf("SchemaError.Error() = %q; want it to name the paths", se.Error())
		}
	}
	if err := llmclient.Validate([]byte(`{"type": "object"`), []byte(`{}`)); err == nil {
		t.Errorf("Validate with a schema that is not JSON = nil; want an error")
	} else if errors.As(err, new(*llmclient.SchemaError)) {
		t.Errorf("Validate with a broken schema returned a *SchemaError; that type is for problems with the document")
	}
}

type triage struct {
	Service  string `json:"service"`
	Severity string `json:"severity"`
	Summary  string `json:"summary"`
}

const triageSchema = `{"type":"object","properties":{"service":{"type":"string"},"severity":{"type":"string","enum":["sev1","sev2","sev3","sev4"]},"summary":{"type":"string","minLength":1}},"required":["service","severity","summary"],"additionalProperties":false}`

func TestVerifyGenerateJSON(t *testing.T) {
	first := "Sure! Here is the JSON:\n```json\n{\"service\": \"checkout\", \"severity\": \"high\"}\n```\nLet me know if you need more."
	srv := fakellm.StartSteps(fakellm.RateLimited(0), fakellm.Text(first), fakellm.Text(`{"service":"checkout","severity":"sev2","summary":"5xx after deploy"}`))
	defer srv.Close()
	req := llmclient.Request{Messages: []llmclient.Message{{Role: "system", Content: "Answer in JSON."}, {Role: "user", Content: "triage this"}}}
	var out triage
	rep, err := client(t, cfg(srv.URL)).GenerateJSON(context.Background(), req, []byte(triageSchema), 2, &out)
	if err != nil {
		t.Fatalf("GenerateJSON = %v; want success after one repair", err)
	}
	if out != (triage{"checkout", "sev2", "5xx after deploy"}) || rep == nil {
		t.Errorf("decoded %+v (reply %v); want the valid second document", out, rep)
	}
	reqs := srv.Requests()
	if len(reqs) != 3 {
		t.Fatalf("server received %d requests; want 3 (a 429, the first answer, one repair)", len(reqs))
	}
	r0 := reqs[1]
	if r0.ResponseFormat == nil || r0.ResponseFormat.Type != "json_schema" || !jsonEqual(r0.ResponseFormat.Schema, []byte(triageSchema)) {
		t.Errorf("request response_format = %+v; want type json_schema carrying the schema", r0.ResponseFormat)
	}
	r1 := reqs[2]
	if len(r1.Messages) != 4 || r1.Messages[2].Role != "assistant" || r1.Messages[2].Content != first || r1.Messages[3].Role != "user" {
		t.Fatalf("repair request messages = %+v; want the original two, then the bad reply as an assistant message, then a user message describing the problems", r1.Messages)
	}
	for _, p := range []string{"$.severity", "$.summary"} {
		if !strings.Contains(r1.Messages[3].Content, p) {
			t.Errorf("repair message %q does not name the failing path %s", r1.Messages[3].Content, p)
		}
	}
	if len(req.Messages) != 2 {
		t.Errorf("GenerateJSON changed the caller's Request.Messages (now %d)", len(req.Messages))
	}
}

func TestVerifyGenerateJSONLimits(t *testing.T) {
	bad := fakellm.Text(`{"service":"checkout","severity":"critical","summary":"x"}`)
	srv := fakellm.Start(fakellm.Loop(bad))
	var out triage
	_, err := client(t, cfg(srv.URL)).GenerateJSON(context.Background(), ask("x"), []byte(triageSchema), 2, &out)
	var se *llmclient.SchemaError
	if !errors.Is(err, llmclient.ErrSchema) || !errors.As(err, &se) || len(se.Problems) == 0 || se.Problems[0].Path != "$.severity" {
		t.Errorf("GenerateJSON that never gets valid output = %v; want ErrSchema wrapping a *SchemaError (problem at $.severity)", err)
	}
	if srv.Count() != 3 {
		t.Errorf("server received %d requests with maxRepairs 2; want 3", srv.Count())
	}
	srv.Close()

	srv = fakellm.Start(fakellm.Loop(fakellm.Text("I think it is checkout, probably sev2.")))
	_, err = client(t, cfg(srv.URL)).GenerateJSON(context.Background(), ask("x"), []byte(triageSchema), 0, &out)
	if !errors.As(err, &se) || se.Problems[0].Path != "$" || srv.Count() != 1 {
		t.Errorf("GenerateJSON(maxRepairs 0) on prose = %v (%d requests); want one request and a problem at $", err, srv.Count())
	}
	srv.Close()

	srv = fakellm.StartSteps(fakellm.Refusal("I can't assess that."), bad)
	_, err = client(t, cfg(srv.URL)).GenerateJSON(context.Background(), ask("x"), []byte(triageSchema), 3, &out)
	if !errors.Is(err, llmclient.ErrRefused) || srv.Count() != 1 {
		t.Errorf("GenerateJSON on a refusal = %v (%d requests); want ErrRefused and no repair attempt", err, srv.Count())
	}
	srv.Close()

	srv = fakellm.StartSteps(fakellm.Truncated(`{"service":"checkout","sev`), bad)
	_, err = client(t, cfg(srv.URL)).GenerateJSON(context.Background(), ask("x"), []byte(triageSchema), 3, &out)
	if !errors.Is(err, llmclient.ErrTruncated) || srv.Count() != 1 {
		t.Errorf("GenerateJSON on a truncated reply = %v (%d requests); want ErrTruncated and no repair (raise max_tokens instead)", err, srv.Count())
	}
	srv.Close()

	srv = fakellm.StartSteps(bad)
	defer srv.Close()
	_, err = client(t, cfg(srv.URL)).GenerateJSON(context.Background(), ask("x"), []byte(`{"type":`), 3, &out)
	if err == nil || srv.Count() != 0 {
		t.Errorf("GenerateJSON with a schema that is not JSON = %v (%d requests); want an error before any request", err, srv.Count())
	}
}

func TestVerifyConcurrentUse(t *testing.T) {
	srv := fakellm.Start(fakellm.Loop(fakellm.Text("ok"), fakellm.Text("ok"), fakellm.Text("ok"), fakellm.RateLimited(0)))
	defer srv.Close()
	c := cfg(srv.URL)
	c.MaxAttempts = 8
	cl := client(t, c)
	var wg sync.WaitGroup
	var mu sync.Mutex
	fails := 0
	for range 20 {
		wg.Go(func() {
			if _, err := cl.Generate(context.Background(), ask("x")); err != nil {
				mu.Lock()
				fails++
				mu.Unlock()
			}
		})
	}
	wg.Wait()
	if fails > 0 {
		t.Errorf("%d of 20 concurrent calls failed against a server that refuses every fourth request", fails)
	}
}

func jsonEqual(a, b []byte) bool {
	var x, y any
	if json.Unmarshal(a, &x) != nil || json.Unmarshal(b, &y) != nil {
		return false
	}
	ja, _ := json.Marshal(x)
	jb, _ := json.Marshal(y)
	return string(ja) == string(jb)
}
GO

RACE=()
cc=$(go env CC); cc=${cc%% *}
if [ "$(go env CGO_ENABLED)" = 1 ] && command -v "${cc:-gcc}" >/dev/null 2>&1; then
    RACE=(-race)
else
    info "no cgo/C compiler: running without the race detector"
fi
info "go test ${RACE[*]} (your tests, the starter's test, and the hidden tests; about 15 seconds)"
if ! go test "${RACE[@]}" -count=1 -timeout 180s ./... >"$T/.out" 2>&1; then
    if grep -qE '^panic: |^fatal error: ' "$T/.out"; then
        grep -m1 -A15 -E '^panic: |^fatal error: ' "$T/.out" | sed 's/^/    /' >&2
        fail "the package crashed under test (see above). A stub that still panics(\"not implemented\") does this too."
    fi
    grep -E '^(\s+\S+\.go:[0-9]+:|--- FAIL|FAIL|WARNING: DATA RACE)' "$T/.out" | head -n 40 | sed 's/^/    /' >&2
    fail "go test fails (hidden tests are named TestVerify*)."
fi

pass "the client retries what it should, stops when it should, streams, and repairs structured output."
