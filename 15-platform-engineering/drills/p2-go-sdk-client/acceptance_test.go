// Acceptance tests for p2-go-sdk-client. verify.sh copies this file into a scratch copy
// of YOUR module as zz_acceptance_test.go and runs it. Don't edit it, and don't copy it
// into your repo: write your own tests next to your code.
//
// It tests only the public API in the README, from the outside (package shipit_test),
// against an httptest server. Any design that behaves as specified passes.
package shipit_test

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"regexp"
	"strings"
	"sync"
	"testing"
	"time"

	shipit "go.example.com/shipit"
)

type hit struct {
	Method, Path, Auth, UA, IdemKey string
	Body                            map[string]any
}

// fake serves a script of responses, one per request, and records every request.
type fake struct {
	mu     sync.Mutex
	hits   []hit
	script []func(w http.ResponseWriter)
}

func (f *fake) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	b, _ := io.ReadAll(r.Body)
	h := hit{Method: r.Method, Path: r.URL.Path, Auth: r.Header.Get("Authorization"),
		UA: r.Header.Get("User-Agent"), IdemKey: r.Header.Get("Idempotency-Key")}
	if len(b) > 0 {
		_ = json.Unmarshal(b, &h.Body)
	}
	f.mu.Lock()
	n := len(f.hits)
	f.hits = append(f.hits, h)
	f.mu.Unlock()
	if n < len(f.script) {
		f.script[n](w)
		return
	}
	status(503, "")(w)
}

func (f *fake) count() int { f.mu.Lock(); defer f.mu.Unlock(); return len(f.hits) }

func status(code int, retryAfter string) func(http.ResponseWriter) {
	return func(w http.ResponseWriter) {
		if retryAfter != "" {
			w.Header().Set("Retry-After", retryAfter)
		}
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("X-Request-Id", "req-"+http.StatusText(code))
		w.WriteHeader(code)
		_, _ = io.WriteString(w, `{"error":{"code":"unavailable","message":"try later"}}`)
	}
}

func jsonBody(code int, body string) func(http.ResponseWriter) {
	return func(w http.ResponseWriter) {
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("X-Request-Id", "req-42")
		w.WriteHeader(code)
		_, _ = io.WriteString(w, body)
	}
}

const dep = `{"id":"d-1","service":"billing","version":"v2.3.1","environment":"prod",
 "status":"running","created_at":"2026-11-20T17:04:05Z","shard":"use2-b","extra":{"x":1}}`

func newClient(t *testing.T, f *fake, opts ...shipit.Option) *shipit.Client {
	t.Helper()
	srv := httptest.NewServer(f)
	t.Cleanup(srv.Close)
	c, err := shipit.New(srv.URL, append([]shipit.Option{shipit.WithToken("tok-123")}, opts...)...)
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	return c
}

func TestAcceptanceVersionIsSemver(t *testing.T) {
	if !regexp.MustCompile(`^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$`).MatchString(shipit.Version) {
		t.Fatalf("shipit.Version = %q: want a semver string without a leading v, like 1.2.0", shipit.Version)
	}
}

func TestAcceptanceTokenFromEnvAndRequired(t *testing.T) {
	t.Setenv("SHIPIT_TOKEN", "")
	if _, err := shipit.New("http://127.0.0.1:1"); err == nil {
		t.Fatal("New with no WithToken and no SHIPIT_TOKEN: want an error, got nil")
	}
	t.Setenv("SHIPIT_TOKEN", "from-env")
	f := &fake{script: []func(http.ResponseWriter){jsonBody(200, dep)}}
	srv := httptest.NewServer(f)
	defer srv.Close()
	c, err := shipit.New(srv.URL)
	if err != nil {
		t.Fatalf("New with SHIPIT_TOKEN set: %v", err)
	}
	if _, err := c.GetDeployment(context.Background(), "d-1"); err != nil {
		t.Fatalf("GetDeployment: %v", err)
	}
	if got := f.hits[0].Auth; got != "Bearer from-env" {
		t.Fatalf("Authorization = %q, want %q", got, "Bearer from-env")
	}
}

func TestAcceptanceGetDecodesAndToleratesNewFields(t *testing.T) {
	f := &fake{script: []func(http.ResponseWriter){jsonBody(200, strings.Replace(dep, "running", "paused", 1))}}
	c := newClient(t, f, shipit.WithUserAgent("billing-ci/7"))
	d, err := c.GetDeployment(context.Background(), "d-1")
	if err != nil {
		t.Fatalf("GetDeployment with unknown fields and an unknown status value: %v (the server is allowed to add both)", err)
	}
	if f.hits[0].Method != "GET" || f.hits[0].Path != "/deployments/d-1" {
		t.Fatalf("request = %s %s, want GET /deployments/d-1", f.hits[0].Method, f.hits[0].Path)
	}
	if d.ID != "d-1" || d.Service != "billing" || d.Version != "v2.3.1" || d.Environment != "prod" || d.Status != "paused" {
		t.Fatalf("decoded %+v", d)
	}
	if want := time.Date(2026, 11, 20, 17, 4, 5, 0, time.UTC); !d.CreatedAt.Equal(want) {
		t.Fatalf("CreatedAt = %v, want %v", d.CreatedAt, want)
	}
	ua := f.hits[0].UA
	if !strings.HasPrefix(ua, "shipit-go/"+shipit.Version) || !strings.HasSuffix(ua, " billing-ci/7") {
		t.Fatalf("User-Agent = %q, want %q", ua, "shipit-go/"+shipit.Version+" billing-ci/7")
	}
	if f.hits[0].Auth != "Bearer tok-123" {
		t.Fatalf("Authorization = %q", f.hits[0].Auth)
	}
}

func TestAcceptanceNotFoundIsATypedError(t *testing.T) {
	f := &fake{script: []func(http.ResponseWriter){jsonBody(404, `{"error":{"code":"not_found","message":"no deployment d-9"}}`)}}
	c := newClient(t, f)
	_, err := c.GetDeployment(context.Background(), "d-9")
	if !errors.Is(err, shipit.ErrNotFound) {
		t.Fatalf("404: errors.Is(err, shipit.ErrNotFound) is false; err = %v", err)
	}
	var ae *shipit.APIError
	if !errors.As(err, &ae) {
		t.Fatalf("404: errors.As(err, *shipit.APIError) is false; err = %v", err)
	}
	if ae.StatusCode != 404 || ae.Code != "not_found" || ae.Message != "no deployment d-9" || ae.RequestID != "req-42" {
		t.Fatalf("APIError = %+v", *ae)
	}
	if f.count() != 1 {
		t.Fatalf("a 404 was retried: %d requests, want 1", f.count())
	}
}

func TestAcceptanceRetriesTransientFailures(t *testing.T) {
	f := &fake{script: []func(http.ResponseWriter){status(503, "0"), status(429, "0"), jsonBody(200, dep)}}
	c := newClient(t, f)
	if _, err := c.GetDeployment(context.Background(), "d-1"); err != nil {
		t.Fatalf("503, 429, then 200: want success, got %v", err)
	}
	if f.count() != 3 {
		t.Fatalf("requests = %d, want 3", f.count())
	}
}

func TestAcceptanceGivesUpAfterMaxRetries(t *testing.T) {
	f := &fake{} // every request gets 503 Retry-After: (none)
	for i := 0; i < 10; i++ {
		f.script = append(f.script, status(503, "0"))
	}
	c := newClient(t, f, shipit.WithMaxRetries(2))
	_, err := c.GetDeployment(context.Background(), "d-1")
	var ae *shipit.APIError
	if !errors.As(err, &ae) || ae.StatusCode != 503 {
		t.Fatalf("after retries run out: want *APIError with StatusCode 503, got %v", err)
	}
	if f.count() != 3 {
		t.Fatalf("WithMaxRetries(2): %d requests, want 3 (one try plus two retries)", f.count())
	}
}

func TestAcceptanceHonoursRetryAfter(t *testing.T) {
	f := &fake{script: []func(http.ResponseWriter){status(503, "1"), jsonBody(200, dep)}}
	c := newClient(t, f)
	start := time.Now()
	if _, err := c.GetDeployment(context.Background(), "d-1"); err != nil {
		t.Fatalf("GetDeployment: %v", err)
	}
	if el := time.Since(start); el < 900*time.Millisecond {
		t.Fatalf("retried after %v; the server said Retry-After: 1", el)
	}
}

func TestAcceptanceCreateIsIdempotentAcrossRetries(t *testing.T) {
	created := strings.Replace(dep, "running", "pending", 1)
	f := &fake{script: []func(http.ResponseWriter){status(503, "0"), jsonBody(201, created)}}
	c := newClient(t, f)
	d, err := c.CreateDeployment(context.Background(), shipit.DeploymentRequest{
		Service: "billing", Version: "v2.3.1", Environment: "prod"})
	if err != nil {
		t.Fatalf("CreateDeployment: %v", err)
	}
	if d.Status != "pending" {
		t.Fatalf("Status = %q, want pending", d.Status)
	}
	a, b := f.hits[0], f.hits[1]
	if a.Method != "POST" || a.Path != "/deployments" {
		t.Fatalf("request = %s %s, want POST /deployments", a.Method, a.Path)
	}
	if a.IdemKey == "" || a.IdemKey != b.IdemKey {
		t.Fatalf("Idempotency-Key: first %q, retry %q; want the same non-empty key on both", a.IdemKey, b.IdemKey)
	}
	if a.Body["service"] != "billing" || a.Body["version"] != "v2.3.1" || a.Body["environment"] != "prod" {
		t.Fatalf("request body = %v", a.Body)
	}
	if _, ok := a.Body["strategy"]; ok {
		t.Fatalf("request body sends an empty strategy (%v); leave unset fields out", a.Body)
	}
	// A second, separate call must not reuse the key.
	f2 := &fake{script: []func(http.ResponseWriter){jsonBody(201, created), jsonBody(201, created)}}
	c2 := newClient(t, f2)
	req := shipit.DeploymentRequest{Service: "billing", Version: "v2.3.1"}
	_, _ = c2.CreateDeployment(context.Background(), req)
	_, _ = c2.CreateDeployment(context.Background(), req)
	if f2.hits[0].IdemKey == f2.hits[1].IdemKey {
		t.Fatalf("two separate CreateDeployment calls sent the same Idempotency-Key %q", f2.hits[0].IdemKey)
	}
}

func TestAcceptanceContextStopsRetries(t *testing.T) {
	f := &fake{}
	for i := 0; i < 10; i++ {
		f.script = append(f.script, status(503, "5"))
	}
	c := newClient(t, f, shipit.WithMaxRetries(5))
	ctx, cancel := context.WithTimeout(context.Background(), 300*time.Millisecond)
	defer cancel()
	start := time.Now()
	_, err := c.GetDeployment(ctx, "d-1")
	if !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("want an error wrapping context.DeadlineExceeded, got %v", err)
	}
	if el := time.Since(start); el > 2*time.Second {
		t.Fatalf("took %v: a cancelled context must interrupt the Retry-After wait", el)
	}
}

func TestAcceptanceCustomHTTPClient(t *testing.T) {
	var used bool
	rt := roundTripFunc(func(r *http.Request) (*http.Response, error) {
		used = true
		return http.DefaultTransport.RoundTrip(r)
	})
	f := &fake{script: []func(http.ResponseWriter){jsonBody(200, dep)}}
	c := newClient(t, f, shipit.WithHTTPClient(&http.Client{Transport: rt}))
	if _, err := c.GetDeployment(context.Background(), "d-1"); err != nil {
		t.Fatalf("GetDeployment: %v", err)
	}
	if !used {
		t.Fatal("WithHTTPClient: the client passed in was not used")
	}
}

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }
