#!/usr/bin/env bash
# Grades the catalog service in work/. Everything runs on a temporary copy, offline,
# against the vendored modules:
#   1. go build, gofmt, go vet
#   2. tests, written below, are added as an external test package (catalog_test). They
#      start your server from catalog.NewServer on an in-memory listener (bufconn), with a
#      fake pricing service that records what reaches it: the deadline it was given, when
#      its context was cancelled, and its metadata. Then they call your server as a client:
#      status codes and error details, auth on unary and streaming calls, deadlines and
#      cancellation passed downstream, the stream's contents, and the health service.
#   3. go test must pass (with the race detector when cgo is available)
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
[ -d "$W/vendor" ] || fail "work/vendor is missing. Copy it back from starter/vendor (the grade runs offline)."
[ -d "$W/gen" ] || fail "work/gen is missing. Copy it back from starter/gen."
export GOTOOLCHAIN=local GOPROXY=off GOFLAGS=-mod=vendor

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cp -R "$W/." "$T/"
cd "$T"
show() { sed 's/^/    /' "$1" | head -n 30 >&2; }

info "go build, gofmt, go vet"
go build ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "the module does not build (vendor/ must be in sync with go.mod: don't add modules)."; }
unformatted=$(find . -name '*.go' -not -path './vendor/*' -not -path './gen/*' -exec gofmt -l {} + 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }

cat > "$T/zz_verify_test.go" <<'GO'
package catalog_test

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"sync"
	"testing"
	"time"

	"google.golang.org/genproto/googleapis/rpc/errdetails"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/health/grpc_health_v1"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
	"google.golang.org/grpc/test/bufconn"
	"google.golang.org/protobuf/types/known/timestamppb"

	"example.com/catalog"
	catalogv1 "example.com/catalog/gen/catalog/v1"
	pricingv1 "example.com/catalog/gen/pricing/v1"
)

// ---- fake pricing ----

type zzCall struct {
	id          string
	received    time.Time
	deadline    time.Time
	hasDeadline bool
	requestID   []string
	done        chan time.Time // receives when the call's context ends
}

type zzPricing struct {
	pricingv1.UnimplementedPricingServiceServer
	mu       sync.Mutex
	calls    []*zzCall
	behavior func(id string) (string, time.Duration) // "ok" | "notfound" | "unavailable" | "block"; delay
}

func (p *zzPricing) GetPrice(ctx context.Context, req *pricingv1.GetPriceRequest) (*pricingv1.GetPriceResponse, error) {
	md, _ := metadata.FromIncomingContext(ctx)
	c := &zzCall{id: req.GetProductId(), received: time.Now(), requestID: md.Get("x-request-id"), done: make(chan time.Time, 1)}
	c.deadline, c.hasDeadline = ctx.Deadline()
	p.mu.Lock()
	p.calls = append(p.calls, c)
	beh := p.behavior
	p.mu.Unlock()
	go func() { <-ctx.Done(); c.done <- time.Now() }()
	what, delay := "ok", time.Duration(0)
	if beh != nil {
		what, delay = beh(req.GetProductId())
	}
	if delay > 0 {
		select {
		case <-time.After(delay):
		case <-ctx.Done():
			return nil, status.FromContextError(ctx.Err()).Err()
		}
	}
	switch what {
	case "notfound":
		return nil, status.Error(codes.NotFound, "no price")
	case "unavailable":
		return nil, status.Error(codes.Unavailable, "pricing database down")
	case "block":
		<-ctx.Done()
		return nil, status.FromContextError(ctx.Err()).Err()
	}
	var n int
	fmt.Sscanf(req.GetProductId(), "p-%d", &n)
	return &pricingv1.GetPriceResponse{Price: &pricingv1.Money{CurrencyCode: "EUR", Units: int64(n), Nanos: 500_000_000}}, nil
}

func (p *zzPricing) set(b func(string) (string, time.Duration)) {
	p.mu.Lock()
	p.behavior = b
	p.mu.Unlock()
}

func (p *zzPricing) all() []*zzCall {
	p.mu.Lock()
	defer p.mu.Unlock()
	return append([]*zzCall(nil), p.calls...)
}

func (p *zzPricing) last(t *testing.T) *zzCall {
	t.Helper()
	c := p.all()
	if len(c) == 0 {
		t.Fatalf("the server never called the pricing service")
	}
	return c[len(c)-1]
}

// ---- harness ----

type zzEnv struct {
	pricing *zzPricing
	catalog catalogv1.CatalogServiceClient
	health  grpc_health_v1.HealthClient
}

func zzListen(t *testing.T, srv *grpc.Server) *grpc.ClientConn {
	t.Helper()
	lis := bufconn.Listen(1 << 20)
	go srv.Serve(lis)
	t.Cleanup(srv.Stop)
	conn, err := grpc.NewClient("passthrough:///bufnet",
		grpc.WithContextDialer(func(ctx context.Context, _ string) (net.Conn, error) { return lis.DialContext(ctx) }),
		grpc.WithTransportCredentials(insecure.NewCredentials()))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close() })
	return conn
}

func zzProducts() []*catalogv1.Product {
	var out []*catalogv1.Product
	for _, n := range []int{12, 3, 7, 1, 9, 5, 10, 2, 8, 4, 6, 11} {
		cat := "tools"
		if n%2 == 0 {
			cat = "garden"
		}
		out = append(out, &catalogv1.Product{
			Id: fmt.Sprintf("p-%03d", n), Name: fmt.Sprintf("product %d", n), Category: cat,
			Price:     &pricingv1.Money{CurrencyCode: "XXX", Units: 999}, // must be ignored
			UpdatedAt: timestamppb.New(time.Date(2026, 3, n, 0, 0, 0, 0, time.UTC)),
		})
	}
	return out
}

func zzStart(t *testing.T, downstream time.Duration) *zzEnv {
	t.Helper()
	p := &zzPricing{}
	ps := grpc.NewServer()
	pricingv1.RegisterPricingServiceServer(ps, p)
	pconn := zzListen(t, ps)

	srv, err := catalog.NewServer(catalog.Config{
		Products:          zzProducts(),
		Pricing:           pricingv1.NewPricingServiceClient(pconn),
		Tokens:            map[string]string{"tok-alice": "alice", "tok-bob": "bob"},
		DownstreamTimeout: downstream,
	})
	if err != nil || srv == nil {
		t.Fatalf("catalog.NewServer = %v, %v; want a server", srv, err)
	}
	conn := zzListen(t, srv)
	return &zzEnv{pricing: p, catalog: catalogv1.NewCatalogServiceClient(conn), health: grpc_health_v1.NewHealthClient(conn)}
}

func zzAuth(ctx context.Context) context.Context {
	return metadata.AppendToOutgoingContext(ctx, "authorization", "Bearer tok-alice")
}

func zzCode(t *testing.T, err error, want codes.Code, what string) *status.Status {
	t.Helper()
	st, ok := status.FromError(err)
	if !ok {
		t.Fatalf("%s: error %v is not a gRPC status", what, err)
	}
	if st.Code() != want {
		t.Fatalf("%s: code %s (%q); want %s", what, st.Code(), st.Message(), want)
	}
	return st
}

// ---- tests ----

func TestZZNewServerNeedsPricing(t *testing.T) {
	if _, err := catalog.NewServer(catalog.Config{}); err == nil {
		t.Fatalf("NewServer without Pricing returned no error")
	}
}

func TestZZGetProduct(t *testing.T) {
	e := zzStart(t, time.Second)
	ctx, cancel := context.WithTimeout(zzAuth(context.Background()), 5*time.Second)
	defer cancel()
	res, err := e.catalog.GetProduct(ctx, &catalogv1.GetProductRequest{Id: "p-007"})
	if err != nil {
		t.Fatalf("GetProduct(p-007): %v", err)
	}
	p := res.GetProduct()
	if p.GetId() != "p-007" || p.GetName() != "product 7" || p.GetCategory() != "tools" || p.GetUpdatedAt().AsTime().Day() != 7 {
		t.Fatalf("GetProduct(p-007) = %v", p)
	}
	if p.GetPrice().GetUnits() != 7 || p.GetPrice().GetNanos() != 500_000_000 || p.GetPrice().GetCurrencyCode() != "EUR" {
		t.Fatalf("GetProduct(p-007): price %v; want the one pricing returned (EUR 7.5)", p.GetPrice())
	}
	if c := e.pricing.last(t); c.id != "p-007" {
		t.Fatalf("pricing was asked about %q, want p-007", c.id)
	}

	// pricing has no price: the product comes back without one
	e.pricing.set(func(string) (string, time.Duration) { return "notfound", 0 })
	res, err = e.catalog.GetProduct(ctx, &catalogv1.GetProductRequest{Id: "p-003"})
	if err != nil {
		t.Fatalf("GetProduct(p-003) when pricing says NOT_FOUND: %v; want the product without a price", err)
	}
	if res.GetProduct().GetPrice() != nil {
		t.Fatalf("GetProduct(p-003) when pricing has no price: price %v; want unset (nil). The price in Config.Products is not a price", res.GetProduct().GetPrice())
	}
	if res.GetProduct().GetName() != "product 3" {
		t.Fatalf("GetProduct(p-003) = %v", res.GetProduct())
	}

	// pricing is down: UNAVAILABLE, not UNKNOWN or INTERNAL, and not a pass-through NOT_FOUND
	e.pricing.set(func(string) (string, time.Duration) { return "unavailable", 0 })
	_, err = e.catalog.GetProduct(ctx, &catalogv1.GetProductRequest{Id: "p-005"})
	zzCode(t, err, codes.Unavailable, "GetProduct while pricing returns UNAVAILABLE")
}

func TestZZStatusCodes(t *testing.T) {
	e := zzStart(t, time.Second)
	ctx, cancel := context.WithTimeout(zzAuth(context.Background()), 5*time.Second)
	defer cancel()
	before := len(e.pricing.all())

	for _, bad := range []string{"", "7", "p-", "p-abc", "p-123456789", "P-007"} {
		_, err := e.catalog.GetProduct(ctx, &catalogv1.GetProductRequest{Id: bad})
		st := zzCode(t, err, codes.InvalidArgument, fmt.Sprintf("GetProduct(%q)", bad))
		var found bool
		for _, d := range st.Details() {
			if br, ok := d.(*errdetails.BadRequest); ok {
				for _, v := range br.GetFieldViolations() {
					if v.GetField() == "id" && v.GetDescription() != "" {
						found = true
					}
				}
			}
		}
		if !found {
			t.Fatalf("GetProduct(%q): INVALID_ARGUMENT without a google.rpc.BadRequest detail naming field \"id\" (details: %v)", bad, st.Details())
		}
	}
	_, err := e.catalog.GetProduct(ctx, &catalogv1.GetProductRequest{Id: "p-404"})
	zzCode(t, err, codes.NotFound, "GetProduct(p-404), a valid id that isn't in the catalogue")
	if n := len(e.pricing.all()) - before; n != 0 {
		t.Fatalf("invalid and unknown ids caused %d pricing calls; check the request before calling downstream", n)
	}
}

func TestZZAuth(t *testing.T) {
	e := zzStart(t, time.Second)
	bg := context.Background()
	cases := map[string]context.Context{
		"no authorization metadata": bg,
		"unknown token":             metadata.AppendToOutgoingContext(bg, "authorization", "Bearer tok-mallory"),
		"no Bearer scheme":          metadata.AppendToOutgoingContext(bg, "authorization", "tok-alice"),
		"Basic scheme":              metadata.AppendToOutgoingContext(bg, "authorization", "Basic dG9rLWFsaWNlOg=="),
	}
	for name, ctx := range cases {
		ctx, cancel := context.WithTimeout(ctx, 2*time.Second)
		_, err := e.catalog.GetProduct(ctx, &catalogv1.GetProductRequest{Id: "p-001"})
		zzCode(t, err, codes.Unauthenticated, "GetProduct with "+name)
		stream, err := e.catalog.ListProducts(ctx, &catalogv1.ListProductsRequest{Category: "tools"})
		if err == nil {
			_, err = stream.Recv()
		}
		zzCode(t, err, codes.Unauthenticated, "ListProducts (a stream) with "+name)
		cancel()
	}
	if n := len(e.pricing.all()); n != 0 {
		t.Fatalf("unauthenticated calls reached pricing %d times; the interceptor must stop them before the handler runs", n)
	}
	ctx := metadata.AppendToOutgoingContext(bg, "authorization", "Bearer tok-bob")
	if _, err := e.catalog.GetProduct(ctx, &catalogv1.GetProductRequest{Id: "p-001"}); err != nil {
		t.Fatalf("GetProduct with bob's token: %v", err)
	}
}

func TestZZHealth(t *testing.T) {
	e := zzStart(t, time.Second)
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second) // no token: probes don't carry one
	defer cancel()
	for _, svc := range []string{"", "catalog.v1.CatalogService"} {
		res, err := e.health.Check(ctx, &grpc_health_v1.HealthCheckRequest{Service: svc})
		if err != nil {
			t.Fatalf("Health.Check(%q) without a token: %v; the health service must answer probes, which carry no credentials", svc, err)
		}
		if res.GetStatus() != grpc_health_v1.HealthCheckResponse_SERVING {
			t.Fatalf("Health.Check(%q) = %s, want SERVING", svc, res.GetStatus())
		}
	}
	_, err := e.health.Check(ctx, &grpc_health_v1.HealthCheckRequest{Service: "no.such.Service"})
	zzCode(t, err, codes.NotFound, "Health.Check of an unknown service")
}

func TestZZDeadlinePropagation(t *testing.T) {
	e := zzStart(t, 2*time.Second)
	ctx, cancel := context.WithTimeout(zzAuth(context.Background()), 300*time.Millisecond)
	defer cancel()
	dl, _ := ctx.Deadline()
	if _, err := e.catalog.GetProduct(ctx, &catalogv1.GetProductRequest{Id: "p-001"}); err != nil {
		t.Fatalf("GetProduct: %v", err)
	}
	c := e.pricing.last(t)
	if !c.hasDeadline {
		t.Fatalf("the pricing call had no deadline; pass the incoming context (it carries the caller's deadline)")
	}
	if c.deadline.After(dl.Add(25 * time.Millisecond)) {
		t.Fatalf("the caller's deadline was 300ms away, but pricing was given %v: the downstream call must not outlive the caller's deadline", c.deadline.Sub(c.received).Round(time.Millisecond))
	}

	// no deadline from the caller: DownstreamTimeout caps the call
	e2 := zzStart(t, 400*time.Millisecond)
	if _, err := e2.catalog.GetProduct(zzAuth(context.Background()), &catalogv1.GetProductRequest{Id: "p-002"}); err != nil {
		t.Fatalf("GetProduct without a deadline: %v", err)
	}
	c = e2.pricing.last(t)
	if !c.hasDeadline {
		t.Fatalf("the caller set no deadline and the pricing call had none either; apply DownstreamTimeout (400ms here)")
	}
	if left := c.deadline.Sub(c.received); left > 450*time.Millisecond || left < 200*time.Millisecond {
		t.Fatalf("with no caller deadline and DownstreamTimeout 400ms, pricing was given %v", left.Round(time.Millisecond))
	}

	// a generous caller deadline is still capped by DownstreamTimeout
	ctx3, cancel3 := context.WithTimeout(zzAuth(context.Background()), 10*time.Second)
	defer cancel3()
	if _, err := e2.catalog.GetProduct(ctx3, &catalogv1.GetProductRequest{Id: "p-003"}); err != nil {
		t.Fatalf("GetProduct: %v", err)
	}
	if left := e2.pricing.last(t).deadline.Sub(e2.pricing.last(t).received); left > 450*time.Millisecond {
		t.Fatalf("caller deadline 10s, DownstreamTimeout 400ms: pricing was given %v; the cap applies too", left.Round(time.Millisecond))
	}
}

func TestZZSlowDownstream(t *testing.T) {
	e := zzStart(t, 5*time.Second)
	e.pricing.set(func(string) (string, time.Duration) { return "block", 0 })

	ctx, cancel := context.WithTimeout(zzAuth(context.Background()), 200*time.Millisecond)
	defer cancel()
	start := time.Now()
	_, err := e.catalog.GetProduct(ctx, &catalogv1.GetProductRequest{Id: "p-001"})
	zzCode(t, err, codes.DeadlineExceeded, "GetProduct with a 200ms deadline while pricing hangs")
	if el := time.Since(start); el > 600*time.Millisecond {
		t.Fatalf("GetProduct with a 200ms deadline returned after %v", el.Round(time.Millisecond))
	}
	c := e.pricing.last(t)
	select {
	case at := <-c.done:
		if at.Sub(start) > 600*time.Millisecond {
			t.Fatalf("pricing's context ended %v after the call started; it should end at the caller's deadline", at.Sub(start).Round(time.Millisecond))
		}
	case <-time.After(time.Second):
		t.Fatalf("1s after the caller's deadline, the pricing call is still running: the deadline didn't reach it")
	}

	// the caller cancels: pricing's context must end too
	ctx2, cancel2 := context.WithCancel(zzAuth(context.Background()))
	errc := make(chan error, 1)
	go func() {
		_, err := e.catalog.GetProduct(ctx2, &catalogv1.GetProductRequest{Id: "p-002"})
		errc <- err
	}()
	time.Sleep(150 * time.Millisecond)
	cancelled := time.Now()
	cancel2()
	select {
	case err := <-errc:
		zzCode(t, err, codes.Canceled, "GetProduct cancelled by the caller")
	case <-time.After(2 * time.Second):
		t.Fatalf("GetProduct did not return after the caller cancelled")
	}
	c = e.pricing.last(t)
	if c.id != "p-002" {
		t.Fatalf("pricing never saw the call for p-002")
	}
	select {
	case at := <-c.done:
		if at.Sub(cancelled) > 300*time.Millisecond {
			t.Fatalf("the pricing call ended %v after the caller cancelled", at.Sub(cancelled).Round(time.Millisecond))
		}
	case <-time.After(time.Second):
		t.Fatalf("the caller cancelled, but the pricing call is still running 1s later: cancellation must reach downstream")
	}
}

func TestZZRequestID(t *testing.T) {
	e := zzStart(t, time.Second)
	ctx := metadata.AppendToOutgoingContext(zzAuth(context.Background()), "x-request-id", "req-4f2a")
	var hdr metadata.MD
	if _, err := e.catalog.GetProduct(ctx, &catalogv1.GetProductRequest{Id: "p-001"}, grpc.Header(&hdr)); err != nil {
		t.Fatalf("GetProduct: %v", err)
	}
	if got := e.pricing.last(t).requestID; len(got) != 1 || got[0] != "req-4f2a" {
		t.Fatalf("the caller sent x-request-id req-4f2a; pricing received %v. Incoming metadata is not forwarded automatically: copy it to the outgoing context", got)
	}
	if got := hdr.Get("x-request-id"); len(got) != 1 || got[0] != "req-4f2a" {
		t.Fatalf("response header x-request-id = %v; want the caller's req-4f2a echoed back", got)
	}
	hdr = nil
	if _, err := e.catalog.GetProduct(zzAuth(context.Background()), &catalogv1.GetProductRequest{Id: "p-002"}, grpc.Header(&hdr)); err != nil {
		t.Fatalf("GetProduct: %v", err)
	}
	got := e.pricing.last(t).requestID
	if len(got) != 1 || got[0] == "" {
		t.Fatalf("no x-request-id from the caller: pricing received %v; want one generated by the server", got)
	}
	if h := hdr.Get("x-request-id"); len(h) != 1 || h[0] != got[0] {
		t.Fatalf("generated x-request-id: pricing got %v, the caller's response header has %v; want the same id in both", got, h)
	}
	hdr = nil
	e.catalog.GetProduct(zzAuth(context.Background()), &catalogv1.GetProductRequest{Id: "p-003"}, grpc.Header(&hdr))
	if again := e.pricing.last(t).requestID; len(again) == 1 && again[0] == got[0] {
		t.Fatalf("two requests without an x-request-id got the same generated id %q", got[0])
	}
}

func TestZZListProducts(t *testing.T) {
	e := zzStart(t, time.Second)
	ctx, cancel := context.WithTimeout(zzAuth(context.Background()), 5*time.Second)
	defer cancel()
	recvAll := func(cat string) ([]*catalogv1.Product, error) {
		stream, err := e.catalog.ListProducts(ctx, &catalogv1.ListProductsRequest{Category: cat})
		if err != nil {
			return nil, err
		}
		var out []*catalogv1.Product
		for {
			m, err := stream.Recv()
			if errors.Is(err, io.EOF) {
				return out, nil
			}
			if err != nil {
				return out, err
			}
			out = append(out, m.GetProduct())
		}
	}
	got, err := recvAll("garden")
	if err != nil {
		t.Fatalf("ListProducts(garden): %v", err)
	}
	var ids []string
	for _, p := range got {
		ids = append(ids, p.GetId())
	}
	want := "[p-002 p-004 p-006 p-008 p-010 p-012]"
	if fmt.Sprint(ids) != want {
		t.Fatalf("ListProducts(garden) streamed %v; want %s (that category only, ascending id)", ids, want)
	}
	for _, p := range got {
		var n int64
		fmt.Sscanf(p.GetId(), "p-%d", &n)
		if p.GetPrice().GetUnits() != n || p.GetPrice().GetCurrencyCode() != "EUR" {
			t.Fatalf("ListProducts(garden): %s has price %v; want pricing's price", p.GetId(), p.GetPrice())
		}
	}
	got, err = recvAll("nothing-here")
	if err != nil || len(got) != 0 {
		t.Fatalf("ListProducts of an empty category: %d messages, %v; want none and OK", len(got), err)
	}
	_, err = recvAll("")
	zzCode(t, err, codes.InvalidArgument, "ListProducts with no category")

	e.pricing.set(func(id string) (string, time.Duration) {
		switch id {
		case "p-005":
			return "notfound", 0
		case "p-009":
			return "unavailable", 0
		}
		return "ok", 0
	})
	got, err = recvAll("tools")
	zzCode(t, err, codes.Unavailable, "ListProducts(tools) when pricing fails for p-009")
	if len(got) != 4 || got[2].GetId() != "p-005" || got[2].GetPrice() != nil || got[3].GetId() != "p-007" {
		t.Fatalf("ListProducts(tools) with p-005 unpriced and pricing failing at p-009: got %d messages; want p-001, p-003, p-005 (no price), p-007, then UNAVAILABLE", len(got))
	}

	// a deadline that runs out mid-stream ends the stream with DEADLINE_EXCEEDED
	e.pricing.set(func(string) (string, time.Duration) { return "ok", 60 * time.Millisecond })
	short, cancelShort := context.WithTimeout(zzAuth(context.Background()), 200*time.Millisecond)
	defer cancelShort()
	stream, err := e.catalog.ListProducts(short, &catalogv1.ListProductsRequest{Category: "tools"})
	n := 0
	for err == nil {
		_, err = stream.Recv()
		if err == nil {
			n++
		}
	}
	if errors.Is(err, io.EOF) || n >= 6 {
		t.Fatalf("a 200ms deadline on a stream of 6 items at 60ms each: got %d items and %v; want it cut short", n, err)
	}
	zzCode(t, err, codes.DeadlineExceeded, "ListProducts past its deadline")
}
GO

race=-race
cc=$(go env CC); cc=${cc%% *}
if [ "$(go env CGO_ENABLED)" != 1 ] || ! command -v "${cc:-gcc}" >/dev/null 2>&1; then
    race=""; info "race detector unavailable (it needs cgo and a C compiler); testing without -race"
fi
info "go test $race (your tests and the verify cases; about 10 seconds)"
if ! go test $race -count=1 -timeout 180s ./... >"$T/.out" 2>&1; then
    grep -E '^(\s+\S+\.go:[0-9]+:|--- FAIL|FAIL|panic|fatal error|\S+\.go:[0-9]+:[0-9]+:|WARNING: DATA RACE)' "$T/.out" | head -n 40 | sed 's/^/    /' >&2
    fail "go test fails."
fi

pass "the catalog service authenticates, validates, returns the right codes and details, passes deadlines, cancellation and request ids downstream, streams, and answers health checks."
