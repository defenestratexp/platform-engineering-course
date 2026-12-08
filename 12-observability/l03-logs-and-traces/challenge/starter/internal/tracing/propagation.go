package tracing

import (
	"context"
	"encoding/hex"
	"fmt"
	"net/http"
	"strings"
)

// Header is the W3C Trace Context header:
//
//	traceparent: 00-<32 hex trace-id>-<16 hex parent-id>-<2 hex flags>
const Header = "traceparent"

// Inject writes the span context carried by ctx into h, so the receiving service can
// continue the trace. It does nothing if ctx carries no valid span context.
func Inject(ctx context.Context, h http.Header) {
	sc := SpanContextFromContext(ctx)
	if !sc.IsValid() {
		return
	}
	flags := "00"
	if sc.Sampled {
		flags = "01"
	}
	h.Set(Header, fmt.Sprintf("00-%s-%s-%s", sc.TraceID, sc.SpanID, flags))
}

// Extract reads a traceparent header. ok is false when the header is missing or
// malformed, in which case the receiver starts a new trace.
func Extract(h http.Header) (sc SpanContext, ok bool) {
	v := strings.TrimSpace(h.Get(Header))
	parts := strings.Split(v, "-")
	if len(parts) != 4 {
		return SpanContext{}, false
	}
	version, flags := parts[0], parts[3]
	if len(version) != 2 || version == "ff" || len(flags) != 2 {
		return SpanContext{}, false
	}
	tid, err := hex.DecodeString(parts[2])
	if err != nil || len(tid) != len(sc.TraceID) {
		return SpanContext{}, false
	}
	sid, err := hex.DecodeString(parts[1])
	if err != nil || len(sid) != len(sc.SpanID) {
		return SpanContext{}, false
	}
	f, err := hex.DecodeString(flags)
	if err != nil {
		return SpanContext{}, false
	}
	copy(sc.TraceID[:], tid)
	copy(sc.SpanID[:], sid)
	sc.Sampled = f[0]&1 == 1
	return sc, true
}

// Middleware starts a server span for every request, named "<METHOD> <route>", as a
// child of the caller's span when the request carries a valid traceparent. The span is
// in r.Context() for the handler.
func Middleware(route string, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		ctx := r.Context()
		if sc, ok := Extract(r.Header); ok {
			ctx = ContextWithRemoteParent(ctx, sc)
		}
		ctx, span := Start(ctx, r.Method+" "+route, Server)
		defer span.End()
		rec := &statusRecorder{ResponseWriter: w, status: http.StatusOK}
		next.ServeHTTP(rec, r.WithContext(ctx))
		span.SetAttr("http.response.status_code", fmt.Sprint(rec.status))
		if rec.status >= 500 {
			span.SetError(http.StatusText(rec.status))
		}
	})
}

type statusRecorder struct {
	http.ResponseWriter
	status int
}

func (r *statusRecorder) WriteHeader(code int) {
	r.status = code
	r.ResponseWriter.WriteHeader(code)
}
