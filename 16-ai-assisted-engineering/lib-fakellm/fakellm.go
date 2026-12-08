// Package fakellm is a deterministic stand-in for a hosted LLM API, for tests and
// challenges that must run offline, with no API key and no real model.
//
// It serves one endpoint, POST /v1/generate, using a small generic JSON shape (see
// Request and Reply). Instead of a model it replays a script: each request it accepts
// gets the next Step, in order. A Step can be a normal reply (text, tool calls, or
// both), an HTTP error (429 with Retry-After, 500, 503, 400), a delay that outlasts the
// client's timeout, a body that is not valid JSON, a refusal, a reply cut off by the
// token limit, or a hand-written server-sent-events stream that breaks halfway.
//
// The server checks every request the way a real API would before it uses a Step:
// invalid JSON, no messages, or a tool call without a matching tool result is
// rejected with 400 and does not consume a Step. Every request that arrives is
// recorded, so a test can check what the client sent.
//
// This file is shared by the module 16 challenges. setup.sh copies it into your work
// module as internal/fakellm, and verify.sh puts the original back before grading.
package fakellm

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
)

// ToolCall is one tool the model asks the client to run. Arguments is a string that
// should contain a JSON object, exactly as written by the model: nothing guarantees it
// is valid JSON or matches the tool's schema.
type ToolCall struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	Arguments string `json:"arguments"`
}

// Message is one entry in the conversation. Role is "system", "user", "assistant" or
// "tool". A tool message answers one tool call: ToolCallID names it, IsError marks a
// failed call.
type Message struct {
	Role       string     `json:"role"`
	Content    string     `json:"content,omitempty"`
	ToolCalls  []ToolCall `json:"tool_calls,omitempty"`
	ToolCallID string     `json:"tool_call_id,omitempty"`
	IsError    bool       `json:"is_error,omitempty"`
}

// ToolDef describes a tool to the model: a name, a description and a JSON Schema for
// its arguments.
type ToolDef struct {
	Name        string          `json:"name"`
	Description string          `json:"description,omitempty"`
	Parameters  json.RawMessage `json:"parameters,omitempty"`
}

// ResponseFormat asks for structured output: {"type": "json_schema", "schema": {...}}.
type ResponseFormat struct {
	Type   string          `json:"type"`
	Schema json.RawMessage `json:"schema,omitempty"`
}

// Request is the body of POST /v1/generate.
type Request struct {
	Model          string          `json:"model"`
	Messages       []Message       `json:"messages"`
	Tools          []ToolDef       `json:"tools,omitempty"`
	Temperature    *float64        `json:"temperature,omitempty"`
	MaxTokens      int             `json:"max_tokens,omitempty"`
	Stream         bool            `json:"stream,omitempty"`
	ResponseFormat *ResponseFormat `json:"response_format,omitempty"`
}

// Usage is what one call was billed for.
type Usage struct {
	InputTokens  int `json:"input_tokens"`
	OutputTokens int `json:"output_tokens"`
}

// Reply is the body of a successful, non-streamed response. FinishReason is "stop"
// (a complete answer), "tool_calls" (the message holds tool calls), "length" (cut off
// by max_tokens), "refusal" (the model declined) or "content_filter".
type Reply struct {
	ID           string  `json:"id"`
	Model        string  `json:"model"`
	Message      Message `json:"message"`
	FinishReason string  `json:"finish_reason"`
	Usage        Usage   `json:"usage"`
}

// ErrorBody is the body of every error response, and of an error that arrives inside a
// 200 response or in the middle of a stream.
type ErrorBody struct {
	Error ErrorDetail `json:"error"`
}

// ErrorDetail says what went wrong. Type is a short machine-readable word such as
// "rate_limited", "overloaded", "invalid_request" or "server_error".
type ErrorDetail struct {
	Type    string `json:"type"`
	Message string `json:"message"`
}

// Step is one scripted response.
type Step struct {
	// Status is the HTTP status. 0 means 200.
	Status int `json:"status,omitempty"`
	// Headers are added to the response (for example Retry-After).
	Headers map[string]string `json:"headers,omitempty"`
	// DelayMS delays the response. If the client gives up first, nothing is sent.
	DelayMS int `json:"delay_ms,omitempty"`
	// Body, when set, is sent as-is (it need not be valid JSON).
	Body string `json:"body,omitempty"`
	// Error, when set, is sent as an ErrorBody with Status, or 500 if Status is 0. Set
	// Status to 200 to script an error that arrives inside a successful response.
	Error *ErrorDetail `json:"error,omitempty"`
	// Reply is a normal reply. For a request with "stream": true it is turned into a
	// server-sent-events stream automatically.
	Reply *Reply `json:"reply,omitempty"`
	// SSE, when set, is written as the response body of a stream, one piece at a time
	// with a flush after each piece. Use it to script broken or unusual streams.
	SSE []string `json:"sse,omitempty"`
	// Cut ends a scripted SSE stream by dropping the connection instead of finishing
	// the response cleanly.
	Cut bool `json:"cut,omitempty"`
}

// Script decides the Step for the n-th accepted request (n counts from 0).
type Script func(n int, req Request) Step

// Steps returns a Script that replays steps in order. Once they run out, every request
// gets a 500 "script exhausted" error.
func Steps(steps ...Step) Script {
	return func(n int, _ Request) Step {
		if n < len(steps) {
			return steps[n]
		}
		return Step{Status: 500, Error: &ErrorDetail{Type: "script_exhausted", Message: fmt.Sprintf("fakellm: script exhausted after %d step(s)", len(steps))}}
	}
}

// Loop returns a Script that repeats steps forever.
func Loop(steps ...Step) Script {
	return func(n int, _ Request) Step { return steps[n%len(steps)] }
}

// ---------------------------------------------------------------- step helpers ----

// Text is a reply with plain text and finish reason "stop".
func Text(s string) Step {
	return Step{Reply: &Reply{Message: Message{Role: "assistant", Content: s}, FinishReason: "stop"}}
}

// Call builds one tool call; args is the raw arguments string.
func Call(id, name, args string) ToolCall { return ToolCall{ID: id, Name: name, Arguments: args} }

// Calls is a reply asking for one or more tool calls, finish reason "tool_calls".
func Calls(calls ...ToolCall) Step {
	return Step{Reply: &Reply{Message: Message{Role: "assistant", ToolCalls: calls}, FinishReason: "tool_calls"}}
}

// TextAndCalls is a reply with some text and tool calls.
func TextAndCalls(text string, calls ...ToolCall) Step {
	s := Calls(calls...)
	s.Reply.Message.Content = text
	return s
}

// Truncated is a reply cut off by the token limit (finish reason "length").
func Truncated(partial string) Step {
	return Step{Reply: &Reply{Message: Message{Role: "assistant", Content: partial}, FinishReason: "length"}}
}

// Refusal is a reply in which the model declines (finish reason "refusal").
func Refusal(text string) Step {
	return Step{Reply: &Reply{Message: Message{Role: "assistant", Content: text}, FinishReason: "refusal"}}
}

// RateLimited is a 429 with Retry-After set to the given number of seconds (omitted
// when seconds < 0).
func RateLimited(seconds int) Step {
	s := Step{Status: 429, Error: &ErrorDetail{Type: "rate_limited", Message: "rate limit exceeded, slow down"}}
	if seconds >= 0 {
		s.Headers = map[string]string{"Retry-After": strconv.Itoa(seconds)}
	}
	return s
}

// Fail is an error response with the given status and error type.
func Fail(status int, typ, msg string) Step {
	return Step{Status: status, Error: &ErrorDetail{Type: typ, Message: msg}}
}

// Hang delays the response by d (longer than the client is willing to wait), then
// sends a text reply if the client is still there.
func Hang(d time.Duration) Step {
	s := Text("too late")
	s.DelayMS = int(d / time.Millisecond)
	return s
}

// Raw sends body as-is with status 200 and a JSON content type.
func Raw(body string) Step { return Step{Body: body} }

// --------------------------------------------------------------------- server ----

// Handler serves the fake API. It is safe for concurrent use.
type Handler struct {
	script Script

	mu       sync.Mutex
	accepted int
	requests []Recorded
}

// Recorded is one request as it arrived.
type Recorded struct {
	Time     time.Time
	Raw      []byte
	Request  Request // zero if Raw was not valid JSON
	Rejected string  // why the request was rejected with 400, or ""
	Step     int     // index of the Step it got, or -1 if rejected
}

// NewHandler returns a Handler that answers with script.
func NewHandler(script Script) *Handler { return &Handler{script: script} }

// Server is a Handler running on a local port.
type Server struct {
	*Handler
	URL string // base URL, for example http://127.0.0.1:41234 (no trailing slash)
	ts  *httptest.Server
}

// Start runs script on a new local server. Close it when done.
func Start(script Script) *Server {
	h := NewHandler(script)
	ts := httptest.NewServer(h)
	return &Server{Handler: h, URL: ts.URL, ts: ts}
}

// StartSteps is Start(Steps(steps...)).
func StartSteps(steps ...Step) *Server { return Start(Steps(steps...)) }

// Close shuts the server down, dropping open connections.
func (s *Server) Close() {
	s.ts.CloseClientConnections()
	s.ts.Close()
}

// Recorded returns every request received so far, rejected ones included.
func (h *Handler) Recorded() []Recorded {
	h.mu.Lock()
	defer h.mu.Unlock()
	return append([]Recorded(nil), h.requests...)
}

// Requests returns the requests that were accepted (got a Step), in order.
func (h *Handler) Requests() []Request {
	var out []Request
	for _, r := range h.Recorded() {
		if r.Step >= 0 {
			out = append(out, r.Request)
		}
	}
	return out
}

// Count is the number of requests that arrived, rejected ones included.
func (h *Handler) Count() int {
	h.mu.Lock()
	defer h.mu.Unlock()
	return len(h.requests)
}

func (h *Handler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != "/v1/generate" {
		writeError(w, http.StatusNotFound, "not_found", "unknown path "+r.URL.Path+"; the API is POST /v1/generate")
		return
	}
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", "POST")
		writeError(w, http.StatusMethodNotAllowed, "invalid_request", "use POST")
		return
	}
	raw, err := io.ReadAll(io.LimitReader(r.Body, 8<<20))
	if err != nil {
		writeError(w, http.StatusBadRequest, "invalid_request", "could not read body: "+err.Error())
		return
	}
	rec := Recorded{Time: time.Now(), Raw: raw, Step: -1}
	var req Request
	dec := json.NewDecoder(bytes.NewReader(raw))
	if err := dec.Decode(&req); err != nil {
		rec.Rejected = "body is not valid JSON: " + err.Error()
	} else {
		rec.Request = req
		rec.Rejected = validate(req)
	}
	h.mu.Lock()
	if rec.Rejected == "" {
		rec.Step = h.accepted
		h.accepted++
	}
	h.requests = append(h.requests, rec)
	h.mu.Unlock()
	if rec.Rejected != "" {
		writeError(w, http.StatusBadRequest, "invalid_request", rec.Rejected)
		return
	}

	step := h.script(rec.Step, req)
	if step.DelayMS > 0 {
		t := time.NewTimer(time.Duration(step.DelayMS) * time.Millisecond)
		select {
		case <-t.C:
		case <-r.Context().Done():
			t.Stop()
			return
		}
	}
	for k, v := range step.Headers {
		w.Header().Set(k, v)
	}
	switch {
	case step.Body != "":
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(statusOr(step.Status, 200))
		io.WriteString(w, step.Body)
	case step.Error != nil:
		writeError(w, statusOr(step.Status, 500), step.Error.Type, step.Error.Message)
	case step.SSE != nil:
		writeSSE(w, step.SSE, step.Cut)
	case step.Reply != nil:
		rep := *step.Reply
		fill(&rep, req)
		if req.Stream {
			writeSSE(w, streamOf(rep), false)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(statusOr(step.Status, 200))
		json.NewEncoder(w).Encode(rep)
	default:
		w.WriteHeader(statusOr(step.Status, 204))
	}
}

func statusOr(s, def int) int {
	if s == 0 {
		return def
	}
	return s
}

func writeError(w http.ResponseWriter, status int, typ, msg string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(ErrorBody{Error: ErrorDetail{Type: typ, Message: msg}})
}

// validate applies the checks a real API applies before running the model.
func validate(req Request) string {
	if len(req.Messages) == 0 {
		return "messages must not be empty"
	}
	pending := map[string]bool{} // tool calls of the last assistant message not yet answered
	seen := map[string]bool{}
	for i, m := range req.Messages {
		switch m.Role {
		case "system", "user", "assistant", "tool":
		default:
			return fmt.Sprintf("messages[%d]: unknown role %q", i, m.Role)
		}
		if m.Role != "tool" && len(pending) > 0 {
			for id := range pending {
				return fmt.Sprintf("messages[%d]: tool call %q has no tool result before this %s message; every tool call needs exactly one tool message with its tool_call_id", i, id, m.Role)
			}
		}
		switch m.Role {
		case "assistant":
			for _, c := range m.ToolCalls {
				if c.ID == "" {
					return fmt.Sprintf("messages[%d]: a tool call has an empty id", i)
				}
				if seen[c.ID] {
					return fmt.Sprintf("messages[%d]: duplicate tool call id %q", i, c.ID)
				}
				seen[c.ID] = true
				pending[c.ID] = true
			}
		case "tool":
			if m.ToolCallID == "" {
				return fmt.Sprintf("messages[%d]: tool message without tool_call_id", i)
			}
			if !pending[m.ToolCallID] {
				return fmt.Sprintf("messages[%d]: tool message answers %q, which is not an unanswered tool call of the previous assistant message", i, m.ToolCallID)
			}
			delete(pending, m.ToolCallID)
		}
	}
	for id := range pending {
		return fmt.Sprintf("tool call %q has no tool result; every tool call needs exactly one tool message with its tool_call_id", id)
	}
	if req.Tools != nil {
		names := map[string]bool{}
		for i, t := range req.Tools {
			if t.Name == "" {
				return fmt.Sprintf("tools[%d]: name is empty", i)
			}
			if names[t.Name] {
				return fmt.Sprintf("tools[%d]: duplicate tool name %q", i, t.Name)
			}
			names[t.Name] = true
		}
	}
	return ""
}

// fill completes a scripted reply: id, model, role and an estimated usage.
func fill(rep *Reply, req Request) {
	if rep.ID == "" {
		rep.ID = fmt.Sprintf("gen-%d", time.Now().UnixNano()%1e9)
	}
	if rep.Model == "" {
		rep.Model = req.Model
		if rep.Model == "" {
			rep.Model = "fake-1"
		}
	}
	if rep.Message.Role == "" {
		rep.Message.Role = "assistant"
	}
	if rep.FinishReason == "" {
		rep.FinishReason = "stop"
		if len(rep.Message.ToolCalls) > 0 {
			rep.FinishReason = "tool_calls"
		}
	}
	if rep.Usage == (Usage{}) {
		in := 0
		for _, m := range req.Messages {
			in += 4 + EstimateTokens(m.Content)
			for _, c := range m.ToolCalls {
				in += EstimateTokens(c.Name + c.Arguments)
			}
		}
		for _, t := range req.Tools {
			in += EstimateTokens(t.Name + t.Description + string(t.Parameters))
		}
		out := 1 + EstimateTokens(rep.Message.Content)
		for _, c := range rep.Message.ToolCalls {
			out += EstimateTokens(c.Name + c.Arguments)
		}
		rep.Usage = Usage{InputTokens: in, OutputTokens: out}
	}
}

// EstimateTokens is the rough rule of thumb of about four bytes per token.
func EstimateTokens(s string) int { return (len(s) + 3) / 4 }

// ---------------------------------------------------------------- streaming ----

// StreamChunk is the JSON carried by one "data:" event of a stream.
type StreamChunk struct {
	Delta        *Delta       `json:"delta,omitempty"`
	FinishReason string       `json:"finish_reason,omitempty"`
	Usage        *Usage       `json:"usage,omitempty"`
	Error        *ErrorDetail `json:"error,omitempty"`
}

// Delta is a piece of the reply. Content pieces are appended in order. Tool call
// pieces are matched by Index: the first piece of a call carries its ID and Name, later
// pieces carry more of Arguments.
type Delta struct {
	Content   string      `json:"content,omitempty"`
	ToolCalls []CallDelta `json:"tool_calls,omitempty"`
}

// CallDelta is a piece of one tool call.
type CallDelta struct {
	Index     int    `json:"index"`
	ID        string `json:"id,omitempty"`
	Name      string `json:"name,omitempty"`
	Arguments string `json:"arguments,omitempty"`
}

// Event formats one SSE event carrying v as JSON.
func Event(v any) string {
	b, _ := json.Marshal(v)
	return "data: " + string(b) + "\n\n"
}

// streamOf turns a reply into SSE pieces: a keep-alive comment, the content in small
// pieces (on rune boundaries), tool calls in pieces, the finish reason, then usage in a
// separate event, then [DONE].
func streamOf(rep Reply) []string {
	out := []string{": keep-alive\n\n"}
	content := rep.Message.Content
	for len(content) > 0 {
		n := 0
		for i := 0; i < 3 && n < len(content); i++ {
			_, size := utf8.DecodeRuneInString(content[n:])
			n += size
		}
		out = append(out, Event(StreamChunk{Delta: &Delta{Content: content[:n]}}))
		content = content[n:]
	}
	for i, c := range rep.Message.ToolCalls {
		out = append(out, Event(StreamChunk{Delta: &Delta{ToolCalls: []CallDelta{{Index: i, ID: c.ID, Name: c.Name}}}}))
		args := c.Arguments
		for len(args) > 0 {
			n := min(5, len(args))
			out = append(out, Event(StreamChunk{Delta: &Delta{ToolCalls: []CallDelta{{Index: i, Arguments: args[:n]}}}}))
			args = args[n:]
		}
	}
	out = append(out, Event(StreamChunk{FinishReason: rep.FinishReason}))
	u := rep.Usage
	out = append(out, Event(StreamChunk{Usage: &u}), "data: [DONE]\n\n")
	return out
}

// writeSSE writes pieces with a flush after each, and splits each piece into two
// network writes so clients see events arrive in fragments, as they do in real life.
func writeSSE(w http.ResponseWriter, pieces []string, cut bool) {
	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("Cache-Control", "no-cache")
	w.WriteHeader(http.StatusOK)
	fl, _ := w.(http.Flusher)
	for _, p := range pieces {
		half := len(p) / 2
		for _, part := range []string{p[:half], p[half:]} {
			if part == "" {
				continue
			}
			if _, err := io.WriteString(w, part); err != nil {
				return
			}
			if fl != nil {
				fl.Flush()
			}
		}
		time.Sleep(time.Millisecond)
	}
	if cut {
		if hj, ok := w.(http.Hijacker); ok {
			if conn, _, err := hj.Hijack(); err == nil {
				conn.Close()
				return
			}
		}
		panic(http.ErrAbortHandler)
	}
}

// SplitLines is a helper for scripted SSE: it joins lines with "\n".
func SplitLines(lines ...string) string { return strings.Join(lines, "\n") }
