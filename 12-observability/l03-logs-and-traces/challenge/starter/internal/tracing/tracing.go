// Package tracing is a deliberately small tracer: spans with W3C trace and span IDs,
// parent links, and a JSON-lines exporter. It has no sampling and no batching, so the
// interesting part, how context moves within and between processes, stays visible.
//
// In a real service you would use the OpenTelemetry SDK instead (see 03 l08); the
// concepts and the wire format are the same.
package tracing

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"io"
	"os"
	"sync"
	"time"
)

// TraceID identifies a whole request across every service it touches.
type TraceID [16]byte

// SpanID identifies one unit of work inside a trace.
type SpanID [8]byte

func (t TraceID) String() string { return hex.EncodeToString(t[:]) }
func (s SpanID) String() string  { return hex.EncodeToString(s[:]) }

// IsValid reports whether the ID is not all zeros (W3C forbids all-zero IDs).
func (t TraceID) IsValid() bool { return t != TraceID{} }

// IsValid reports whether the ID is not all zeros.
func (s SpanID) IsValid() bool { return s != SpanID{} }

// SpanContext is the part of a span that crosses process boundaries.
type SpanContext struct {
	TraceID TraceID
	SpanID  SpanID
	Sampled bool
}

// IsValid reports whether both IDs are valid.
func (sc SpanContext) IsValid() bool { return sc.TraceID.IsValid() && sc.SpanID.IsValid() }

// Kind says what role a span plays.
type Kind string

const (
	Server   Kind = "server"   // handling an incoming request
	Client   Kind = "client"   // making an outgoing request
	Internal Kind = "internal" // work inside the process
)

// Span is one timed unit of work.
type Span struct {
	mu     sync.Mutex
	name   string
	kind   Kind
	sc     SpanContext
	parent SpanID
	start  time.Time
	attrs  map[string]string
	errMsg string
	ended  bool
}

// SpanContext returns the span's IDs.
func (s *Span) SpanContext() SpanContext { return s.sc }

// SetAttr records a key/value fact about the work.
func (s *Span) SetAttr(key, value string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.attrs == nil {
		s.attrs = map[string]string{}
	}
	s.attrs[key] = value
}

// SetError marks the span as failed.
func (s *Span) SetError(msg string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.errMsg = msg
}

// End finishes the span and exports it. Calling End twice exports once.
func (s *Span) End() {
	s.mu.Lock()
	if s.ended {
		s.mu.Unlock()
		return
	}
	s.ended = true
	rec := record{
		TraceID:    s.sc.TraceID.String(),
		SpanID:     s.sc.SpanID.String(),
		Name:       s.name,
		Kind:       string(s.kind),
		Service:    service,
		Start:      s.start.UTC().Format(time.RFC3339Nano),
		End:        time.Now().UTC().Format(time.RFC3339Nano),
		Attributes: s.attrs,
		Error:      s.errMsg,
	}
	if s.parent.IsValid() {
		rec.ParentSpanID = s.parent.String()
	}
	s.mu.Unlock()
	export(rec)
}

type spanKey struct{}
type remoteKey struct{}

// ContextWithSpan returns a copy of ctx that carries span.
func ContextWithSpan(ctx context.Context, span *Span) context.Context {
	return context.WithValue(ctx, spanKey{}, span)
}

// SpanFromContext returns the span in ctx, or nil.
func SpanFromContext(ctx context.Context) *Span {
	s, _ := ctx.Value(spanKey{}).(*Span)
	return s
}

// ContextWithRemoteParent returns a copy of ctx that carries a span context received
// from another process. The next span started from it becomes its child.
func ContextWithRemoteParent(ctx context.Context, sc SpanContext) context.Context {
	return context.WithValue(ctx, remoteKey{}, sc)
}

// SpanContextFromContext returns the IDs of the current span in ctx, or of the remote
// parent if there is no local span yet. The result is invalid if ctx carries neither.
func SpanContextFromContext(ctx context.Context) SpanContext {
	if s := SpanFromContext(ctx); s != nil {
		return s.sc
	}
	sc, _ := ctx.Value(remoteKey{}).(SpanContext)
	return sc
}

// Start begins a span. Its parent is whatever span context ctx carries; with none, the
// span is the root of a new trace. Pass the returned context to anything that should
// be a child of this span.
func Start(ctx context.Context, name string, kind Kind) (context.Context, *Span) {
	parent := SpanContextFromContext(ctx)
	s := &Span{name: name, kind: kind, start: time.Now()}
	if parent.IsValid() {
		s.sc.TraceID = parent.TraceID
		s.parent = parent.SpanID
	} else {
		s.sc.TraceID = newTraceID()
	}
	s.sc.SpanID = newSpanID()
	s.sc.Sampled = true
	return ContextWithSpan(ctx, s), s
}

func newTraceID() (t TraceID) {
	for !t.IsValid() {
		rand.Read(t[:])
	}
	return t
}

func newSpanID() (s SpanID) {
	for !s.IsValid() {
		rand.Read(s[:])
	}
	return s
}

// ------------------------------------------------------------------ export ----

type record struct {
	TraceID      string            `json:"trace_id"`
	SpanID       string            `json:"span_id"`
	ParentSpanID string            `json:"parent_span_id,omitempty"`
	Name         string            `json:"name"`
	Kind         string            `json:"kind"`
	Service      string            `json:"service"`
	Start        string            `json:"start"`
	End          string            `json:"end"`
	Attributes   map[string]string `json:"attributes,omitempty"`
	Error        string            `json:"error,omitempty"`
}

var (
	outMu   sync.Mutex
	out     io.Writer = io.Discard
	service string
)

func export(r record) {
	b, _ := json.Marshal(r)
	outMu.Lock()
	defer outMu.Unlock()
	out.Write(append(b, '\n'))
}

// Init names the service and opens the span output: the file named by TRACE_FILE
// (appended to), or standard error when it is unset. Call the returned function on exit.
func Init(serviceName string) (func() error, error) {
	service = serviceName
	path := os.Getenv("TRACE_FILE")
	if path == "" {
		out = os.Stderr
		return func() error { return nil }, nil
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644)
	if err != nil {
		return nil, err
	}
	out = f
	return f.Close, nil
}
