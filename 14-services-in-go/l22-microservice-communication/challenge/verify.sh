#!/usr/bin/env bash
# Grades the order service in work/. Everything runs on a temporary copy, offline,
# standard library only:
#   1. go build, gofmt, go vet; the course's sim/ packages and events.go must be unchanged
#   2. tests, written below, are added as an external test package (orders_test). They
#      wire your Service, Relay, Consumer and PaymentsClient to the course's simulators
#      and check outcomes only: what the payment provider authorized, what the broker
#      delivered and dead-lettered, and the stock and reservations in the inventory
#      database. A fake clock drives the circuit breaker. The last test runs the whole
#      flow under chaos with several seeds.
#   3. go test must pass (with the race detector when cgo is available)
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
export GOTOOLCHAIN=local GOPROXY=off GOFLAGS=

for f in sim/broker/broker.go sim/store/store.go sim/payments/payments.go events.go; do
    cmp -s "$DRILL_DIR/starter/$f" "$W/$f" \
        || fail "work/$f differs from starter/$f. It's part of the environment, not the exercise: copy it back."
done

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cp -R "$W/." "$T/"
cd "$T"
show() { sed 's/^/    /' "$1" | head -n 30 >&2; }

info "go build, gofmt, go vet"
go build ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "the module does not build."; }
unformatted=$(find . -name '*.go' -exec gofmt -l {} + 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }

cat > "$T/zz_verify_test.go" <<'GO'
package orders_test

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math/rand/v2"
	"net/http/httptest"
	"sort"
	"strconv"
	"sync"
	"testing"
	"time"

	"example.com/orders"
	"example.com/orders/sim/broker"
	"example.com/orders/sim/payments"
	"example.com/orders/sim/store"
)

// ---- helpers ----

type zzClock struct {
	mu sync.Mutex
	t  time.Time
}

func (c *zzClock) Now() time.Time      { c.mu.Lock(); defer c.mu.Unlock(); return c.t }
func (c *zzClock) Add(d time.Duration) { c.mu.Lock(); c.t = c.t.Add(d); c.mu.Unlock() }

func zzProvider(t *testing.T, o payments.Options) (*payments.Provider, string) {
	p := payments.New(o)
	s := httptest.NewServer(p)
	t.Cleanup(s.Close)
	return p, s.URL
}

func zzNoBreaker(url string) orders.ClientConfig {
	return orders.ClientConfig{BaseURL: url, MaxAttempts: 5, BaseDelay: time.Millisecond, MaxTokens: 1000, TokenRatio: 1}
}

func zzClient(t *testing.T, cfg orders.ClientConfig) *orders.PaymentsClient {
	t.Helper()
	c, err := orders.NewPaymentsClient(cfg)
	if err != nil || c == nil {
		t.Fatalf("NewPaymentsClient(%+v) = %v, %v; want a client", cfg, c, err)
	}
	return c
}

func zzSeed(t *testing.T, db *store.DB, skus ...string) {
	t.Helper()
	err := db.Update(func(tx *store.Tx) error {
		for _, s := range skus {
			tx.Put(orders.TableStock, s, []byte("1000"))
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
}

func zzStock(t *testing.T, db *store.DB) map[string]int {
	t.Helper()
	out := map[string]int{}
	db.View(func(tx *store.Tx) error {
		for _, k := range tx.Keys(orders.TableStock) {
			v, _ := tx.Get(orders.TableStock, k)
			n, err := strconv.Atoi(string(v))
			if err != nil {
				t.Fatalf("stock for %s is %q, not a decimal integer", k, v)
			}
			out[k] = n
		}
		return nil
	})
	return out
}

func zzReservations(t *testing.T, db *store.DB) map[string][]orders.Item {
	t.Helper()
	out := map[string][]orders.Item{}
	db.View(func(tx *store.Tx) error {
		for _, k := range tx.Keys(orders.TableReservations) {
			v, _ := tx.Get(orders.TableReservations, k)
			var items []orders.Item
			if err := json.Unmarshal(v, &items); err != nil {
				t.Fatalf("reservation %s is %q, not a JSON array of items", k, v)
			}
			out[k] = items
		}
		return nil
	})
	return out
}

func zzMsg(t *testing.T, ev orders.Event) broker.Message {
	b, err := json.Marshal(ev)
	if err != nil {
		t.Fatal(err)
	}
	return broker.Message{ID: ev.EventID, Topic: orders.TopicOrders, Key: ev.OrderID, Body: b, Attempt: 1}
}

func zzDrainRelay(t *testing.T, r *orders.Relay) {
	t.Helper()
	ctx := context.Background()
	for i, idle := 0, 0; idle < 3; i++ {
		if i > 2000 {
			t.Fatalf("the relay never emptied the outbox (2000 rounds)")
		}
		n, err := r.RunOnce(ctx)
		if n == 0 && err == nil {
			idle++
		} else {
			idle = 0
		}
	}
}

func zzDrain(t *testing.T, b *broker.Broker) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	if err := b.Drain(ctx); err != nil {
		t.Fatalf("the broker still had undelivered messages after 20s (a handler that blocks, or keeps failing?)")
	}
	if d := b.DeadLetters(); len(d) > 0 {
		t.Fatalf("%d message(s) were dead-lettered after 25 failed deliveries, e.g. %s", len(d), d[0].Body)
	}
}

// ---- payments client ----

func TestZZClientConfig(t *testing.T) {
	good := orders.ClientConfig{BaseURL: "http://127.0.0.1:1", MaxAttempts: 3, BaseDelay: time.Millisecond,
		MaxTokens: 10, TokenRatio: 0.1, Window: 10, MinRequests: 5, FailureRatio: 0.5, OpenFor: time.Second, HalfOpenProbes: 1}
	zzClient(t, good)
	bad := map[string]func(*orders.ClientConfig){
		"relative BaseURL":   func(c *orders.ClientConfig) { c.BaseURL = "/pay" },
		"MaxAttempts 0":      func(c *orders.ClientConfig) { c.MaxAttempts = 0 },
		"BaseDelay 0":        func(c *orders.ClientConfig) { c.BaseDelay = 0 },
		"MaxTokens 0":        func(c *orders.ClientConfig) { c.MaxTokens = 0 },
		"TokenRatio 0":       func(c *orders.ClientConfig) { c.TokenRatio = 0 },
		"MinRequests 0":      func(c *orders.ClientConfig) { c.MinRequests = 0 },
		"MinRequests>Window": func(c *orders.ClientConfig) { c.MinRequests = 11 },
		"FailureRatio 0":     func(c *orders.ClientConfig) { c.FailureRatio = 0 },
		"FailureRatio 1.5":   func(c *orders.ClientConfig) { c.FailureRatio = 1.5 },
		"OpenFor 0":          func(c *orders.ClientConfig) { c.OpenFor = 0 },
		"HalfOpenProbes 0":   func(c *orders.ClientConfig) { c.HalfOpenProbes = 0 },
	}
	for name, mut := range bad {
		c := good
		mut(&c)
		if _, err := orders.NewPaymentsClient(c); err == nil {
			t.Errorf("NewPaymentsClient with %s returned no error", name)
		}
	}
	off := good
	off.Window, off.MinRequests, off.FailureRatio, off.OpenFor, off.HalfOpenProbes = 0, 0, 0, 0, 0
	if c := zzClient(t, off); c.State() != "closed" {
		t.Fatalf("breaker disabled (Window 0): State() = %q, want closed", c.State())
	}
}

func TestZZClientRetriesSafely(t *testing.T) {
	p, url := zzProvider(t, payments.Options{AmbiguousFirst: 2})
	c := zzClient(t, zzNoBreaker(url))
	if err := c.Authorize(context.Background(), "ord-amb", 1999); err != nil {
		t.Fatalf("Authorize when the first two answers are lost (processed, then 503): %v; want success on the 3rd attempt", err)
	}
	if n := p.Requests(); n != 3 {
		t.Fatalf("Authorize made %d requests, want 3", n)
	}
	if n := p.Authorizations()["ord-amb"]; n != 1 {
		t.Fatalf("the provider holds %d authorizations for one order: the retries of an ambiguous failure each charged again. Send the same Idempotency-Key on every attempt", n)
	}

	p2, url2 := zzProvider(t, payments.Options{})
	c2 := zzClient(t, zzNoBreaker(url2))
	err := c2.Authorize(context.Background(), "ord-big", 2_000_000)
	if !errors.Is(err, orders.ErrDeclined) {
		t.Fatalf("Authorize of a declined payment (402): %v; want an error wrapping ErrDeclined", err)
	}
	if p2.Requests() != 1 {
		t.Fatalf("a 402 was retried (%d requests); a decline is an answer, not a failure", p2.Requests())
	}

	p3, url3 := zzProvider(t, payments.Options{FailFirst: 1})
	c3 := zzClient(t, zzNoBreaker(url3))
	if err := c3.Authorize(context.Background(), "ord-503", 5); err != nil || p3.Requests() != 2 {
		t.Fatalf("one 503 then success: err %v after %d requests; want success after 2", err, p3.Requests())
	}

	ctx, cancel := context.WithTimeout(context.Background(), 100*time.Millisecond)
	defer cancel()
	slow, urlSlow := zzProvider(t, payments.Options{Latency: 2 * time.Second})
	_ = slow
	start := time.Now()
	if err := zzClient(t, zzNoBreaker(urlSlow)).Authorize(ctx, "ord-slow", 5); err == nil {
		t.Fatalf("Authorize against a 2s provider with a 100ms deadline returned no error")
	}
	if el := time.Since(start); el > 600*time.Millisecond {
		t.Fatalf("Authorize ignored its 100ms deadline (returned after %v)", el.Round(time.Millisecond))
	}
}

func TestZZRetryBudget(t *testing.T) {
	p, url := zzProvider(t, payments.Options{})
	c := zzClient(t, orders.ClientConfig{BaseURL: url, MaxAttempts: 4, BaseDelay: time.Millisecond, MaxTokens: 10, TokenRatio: 0.1})
	ctx := context.Background()
	p.SetDown(true)
	for i := range 100 {
		if err := c.Authorize(ctx, fmt.Sprintf("down-%d", i), 5); err == nil {
			t.Fatalf("Authorize while the provider is down returned no error")
		}
	}
	if n := p.Requests(); n < 100 || n > 110 {
		t.Fatalf("100 calls with MaxAttempts 4 during an outage sent %d requests; the retry budget (MaxTokens 10, retries only while tokens > 5) should stop retries after a few failures: about 103, not 400", n)
	}
	p.SetDown(false)
	for i := range 75 {
		if err := c.Authorize(ctx, fmt.Sprintf("up-%d", i), 5); err != nil {
			t.Fatalf("Authorize after recovery: %v", err)
		}
	}
	before := p.Requests()
	p.SetDown(true)
	c.Authorize(ctx, "after-recovery", 5)
	if n := p.Requests() - before; n != 3 {
		t.Fatalf("after 75 successes (tokens 7.5) one failing call sent %d requests; want 3: each failure costs a token (7.5 -> 6.5 -> 5.5 -> 4.5) and a retry is allowed only while tokens > MaxTokens/2 = 5", n)
	}
}

func TestZZBreakerSchedule(t *testing.T) {
	clk := &zzClock{t: time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)}
	p, url := zzProvider(t, payments.Options{})
	c := zzClient(t, orders.ClientConfig{BaseURL: url, MaxAttempts: 1, BaseDelay: time.Millisecond, MaxTokens: 1000, TokenRatio: 1,
		Window: 10, MinRequests: 5, FailureRatio: 0.5, OpenFor: 30 * time.Second, HalfOpenProbes: 2, Now: clk.Now})
	ctx := context.Background()
	call := func(ok bool) error {
		p.SetDown(!ok)
		return c.Authorize(ctx, "o", 5)
	}
	wantState := func(want, when string) {
		t.Helper()
		if got := c.State(); got != want {
			t.Fatalf("%s: State() = %q, want %q", when, got, want)
		}
	}
	// S F S S F S F: 3 failures in 7 outcomes (43%) stays closed
	for i, ok := range []bool{true, false, true, true, false, true, false} {
		call(ok)
		wantState("closed", fmt.Sprintf("after outcome %d of S F S S F S F", i+1))
	}
	call(false) // 4 of 8 = 50%
	wantState("open", "after S F S S F S F F (4 failures in 8, ratio 0.5)")

	before := p.Requests()
	start := time.Now()
	if err := call(true); !errors.Is(err, orders.ErrCircuitOpen) {
		t.Fatalf("a call while open: %v; want an error wrapping ErrCircuitOpen", err)
	}
	if p.Requests() != before || time.Since(start) > 50*time.Millisecond {
		t.Fatalf("an open breaker must fail fast and send nothing")
	}
	clk.Add(29 * time.Second)
	wantState("open", "29s after opening (OpenFor 30s)")
	clk.Add(time.Second)
	wantState("half-open", "30s after opening")

	if err := call(true); err != nil {
		t.Fatalf("first half-open probe against a healthy provider: %v", err)
	}
	wantState("half-open", "after 1 of 2 successful probes")
	if err := call(true); err != nil {
		t.Fatalf("second probe: %v", err)
	}
	wantState("closed", "after 2 of 2 successful probes")

	// the window slides: 10 successes, then failures
	for range 10 {
		call(true)
	}
	for i := range 4 {
		call(false)
		wantState("closed", fmt.Sprintf("10 successes then %d failures (the last 10 outcomes hold %d failures)", i+1, i+1))
	}
	call(false)
	wantState("open", "10 successes then 5 failures: the last 10 outcomes are 5 S and 5 F. The window keeps only the last Window outcomes")

	// a failed probe re-opens for a full OpenFor
	clk.Add(30 * time.Second)
	wantState("half-open", "30s later")
	if err := call(false); err == nil {
		t.Fatalf("a probe against a failing provider returned no error")
	}
	wantState("open", "after a failed probe")
	clk.Add(29 * time.Second)
	wantState("open", "29s after the failed probe")
	clk.Add(time.Second)
	wantState("half-open", "30s after the failed probe")

	// MinRequests: 4 failures out of 4 is not enough evidence
	clk2 := &zzClock{t: clk.Now()}
	p2, url2 := zzProvider(t, payments.Options{})
	c2 := zzClient(t, orders.ClientConfig{BaseURL: url2, MaxAttempts: 1, BaseDelay: time.Millisecond, MaxTokens: 1000, TokenRatio: 1,
		Window: 10, MinRequests: 5, FailureRatio: 0.5, OpenFor: 30 * time.Second, HalfOpenProbes: 1, Now: clk2.Now})
	p2.SetDown(true)
	for range 4 {
		c2.Authorize(ctx, "m", 5)
	}
	if c2.State() != "closed" {
		t.Fatalf("4 failures with MinRequests 5: State() = %q, want closed", c2.State())
	}
}

func TestZZHalfOpenProbeLimit(t *testing.T) {
	clk := &zzClock{t: time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)}
	p, url := zzProvider(t, payments.Options{Latency: 150 * time.Millisecond})
	c := zzClient(t, orders.ClientConfig{BaseURL: url, MaxAttempts: 1, BaseDelay: time.Millisecond, MaxTokens: 1000, TokenRatio: 1,
		Window: 5, MinRequests: 2, FailureRatio: 1, OpenFor: 10 * time.Second, HalfOpenProbes: 2, Now: clk.Now})
	ctx := context.Background()
	p.SetDown(true)
	c.Authorize(ctx, "x", 5)
	c.Authorize(ctx, "x", 5)
	if c.State() != "open" {
		t.Fatalf("2 failures with MinRequests 2, FailureRatio 1: State() = %q, want open", c.State())
	}
	clk.Add(10 * time.Second)
	p.SetDown(false)
	before := p.Requests()
	var wg sync.WaitGroup
	var mu sync.Mutex
	ok, refused := 0, 0
	for i := range 5 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			err := c.Authorize(ctx, fmt.Sprintf("probe-%d", i), 5)
			mu.Lock()
			defer mu.Unlock()
			switch {
			case err == nil:
				ok++
			case errors.Is(err, orders.ErrCircuitOpen):
				refused++
			}
		}()
	}
	wg.Wait()
	if n := p.Requests() - before; n != 2 || ok != 2 || refused != 3 {
		t.Fatalf("5 concurrent calls while half-open with HalfOpenProbes 2: %d reached the provider, %d succeeded, %d refused with ErrCircuitOpen; want 2, 2, 3", n, ok, refused)
	}
	if c.State() != "closed" {
		t.Fatalf("after 2 successful probes: State() = %q, want closed", c.State())
	}
}

func TestZZBreakerStopsRetries(t *testing.T) {
	p, url := zzProvider(t, payments.Options{})
	c := zzClient(t, orders.ClientConfig{BaseURL: url, MaxAttempts: 5, BaseDelay: time.Millisecond, MaxTokens: 1000, TokenRatio: 1,
		Window: 4, MinRequests: 2, FailureRatio: 1, OpenFor: time.Minute, HalfOpenProbes: 1})
	p.SetDown(true)
	err := c.Authorize(context.Background(), "s", 5)
	if n := p.Requests(); n != 2 {
		t.Fatalf("MaxAttempts 5, breaker opening after 2 failures: %d requests; the breaker must stop the remaining retries", n)
	}
	if !errors.Is(err, orders.ErrCircuitOpen) {
		t.Fatalf("a call whose retries were cut off by the breaker: %v; want an error wrapping ErrCircuitOpen", err)
	}
}

// ---- order service, outbox, relay ----

type zzSystem struct {
	ordersDB, invDB *store.DB
	pay             *payments.Provider
	client          *orders.PaymentsClient
	svc             *orders.Service
	relay           *orders.Relay
	b               *broker.Broker
}

func zzWire(t *testing.T, bo broker.Options, po payments.Options) *zzSystem {
	t.Helper()
	s := &zzSystem{ordersDB: store.New(), invDB: store.New()}
	var url string
	s.pay, url = zzProvider(t, po)
	s.client = zzClient(t, zzNoBreaker(url))
	s.b = broker.New(bo)
	t.Cleanup(s.b.Close)
	s.svc = orders.NewService(s.ordersDB, s.client)
	s.relay = orders.NewRelay(s.ordersDB, s.b)
	if s.svc == nil || s.relay == nil {
		t.Fatalf("NewService or NewRelay returned nil")
	}
	c := orders.NewConsumer(s.invDB)
	if c == nil {
		t.Fatalf("NewConsumer returned nil")
	}
	s.b.Subscribe(orders.TopicOrders, c.Handle)
	zzSeed(t, s.invDB, "SKU-A", "SKU-B", "SKU-C")
	return s
}

func TestZZPlaceOrderWithoutBroker(t *testing.T) {
	s := zzWire(t, broker.Options{}, payments.Options{})
	ctx := context.Background()
	s.b.SetDown(true)
	for i := range 10 {
		o, err := s.svc.PlaceOrder(ctx, orders.PlaceOrderRequest{OrderID: fmt.Sprintf("o-%d", i), Items: []orders.Item{{SKU: "SKU-A", Qty: 2}, {SKU: "SKU-B", Qty: 1}}, AmountCents: 2500})
		if err != nil {
			t.Fatalf("PlaceOrder while the broker is down: %v. Taking an order must not depend on the broker: write the event to an outbox in the same transaction", err)
		}
		if o.ID != fmt.Sprintf("o-%d", i) || o.Status != orders.StatusPlaced || len(o.Items) != 2 || o.AmountCents != 2500 {
			t.Fatalf("PlaceOrder returned %+v", o)
		}
	}
	if n, err := s.relay.RunOnce(ctx); err == nil || n != 0 {
		t.Fatalf("RunOnce with the broker down = %d, %v; want 0 and an error", n, err)
	}
	s.b.SetDown(false)
	if n, err := s.relay.RunOnce(ctx); err != nil || n != 10 {
		t.Fatalf("RunOnce after the broker came back = %d, %v; want the 10 waiting events", n, err)
	}
	if n, err := s.relay.RunOnce(ctx); err != nil || n != 0 {
		t.Fatalf("a second RunOnce = %d, %v; want 0 (sent events leave the outbox)", n, err)
	}
	zzDrain(t, s.b)
	st := zzStock(t, s.invDB)
	if st["SKU-A"] != 980 || st["SKU-B"] != 990 || st["SKU-C"] != 1000 {
		t.Fatalf("stock after 10 orders of 2 A + 1 B: %v; want A 980, B 990, C 1000", st)
	}
	if r := zzReservations(t, s.invDB); len(r) != 10 || len(r["o-3"]) != 2 {
		t.Fatalf("reservations: %v; want one per order, holding its items", r)
	}
}

func TestZZPlaceOrderRules(t *testing.T) {
	s := zzWire(t, broker.Options{}, payments.Options{})
	ctx := context.Background()
	for name, req := range map[string]orders.PlaceOrderRequest{
		"no OrderID":  {Items: []orders.Item{{SKU: "SKU-A", Qty: 1}}},
		"no items":    {OrderID: "bad-1"},
		"qty 0":       {OrderID: "bad-2", Items: []orders.Item{{SKU: "SKU-A", Qty: 0}}},
		"no SKU":      {OrderID: "bad-3", Items: []orders.Item{{Qty: 1}}},
		"negative $$": {OrderID: "bad-4", Items: []orders.Item{{SKU: "SKU-A", Qty: 1}}, AmountCents: -1},
	} {
		if _, err := s.svc.PlaceOrder(ctx, req); !errors.Is(err, orders.ErrInvalid) {
			t.Fatalf("PlaceOrder with %s: %v; want an error wrapping ErrInvalid", name, err)
		}
	}
	if s.pay.Requests() != 0 {
		t.Fatalf("invalid orders reached the payment provider")
	}

	req := orders.PlaceOrderRequest{OrderID: "dup-1", Items: []orders.Item{{SKU: "SKU-C", Qty: 3}}, AmountCents: 900}
	if _, err := s.svc.PlaceOrder(ctx, req); err != nil {
		t.Fatal(err)
	}
	reqs := s.pay.Requests()
	o, err := s.svc.PlaceOrder(ctx, req)
	if err != nil || o.ID != "dup-1" || o.Status != orders.StatusPlaced {
		t.Fatalf("placing the same OrderID again = %+v, %v; want the existing order", o, err)
	}
	if s.pay.Requests() != reqs {
		t.Fatalf("placing an existing OrderID again called the payment provider")
	}
	if n, _ := s.relay.RunOnce(ctx); n != 1 {
		t.Fatalf("an order placed twice produced %d events; want 1", n)
	}

	// the commit fails after payment was authorized: nothing is stored, and the caller's retry
	// neither charges twice nor loses the event
	s.ordersDB.FailCommits(1)
	if _, err := s.svc.PlaceOrder(ctx, orders.PlaceOrderRequest{OrderID: "cf-1", Items: []orders.Item{{SKU: "SKU-A", Qty: 1}}, AmountCents: 100}); err == nil {
		t.Fatalf("PlaceOrder whose transaction failed to commit returned no error")
	}
	if _, err := s.svc.GetOrder(ctx, "cf-1"); !errors.Is(err, orders.ErrNotFound) {
		t.Fatalf("GetOrder of an order whose commit failed: %v; want ErrNotFound", err)
	}
	if n, _ := s.relay.RunOnce(ctx); n != 0 {
		t.Fatalf("an order whose commit failed still produced %d event(s): a ghost order downstream", n)
	}
	if _, err := s.svc.PlaceOrder(ctx, orders.PlaceOrderRequest{OrderID: "cf-1", Items: []orders.Item{{SKU: "SKU-A", Qty: 1}}, AmountCents: 100}); err != nil {
		t.Fatalf("retrying PlaceOrder after a failed commit: %v", err)
	}
	if n := s.pay.Authorizations()["cf-1"]; n != 1 {
		t.Fatalf("order cf-1 was authorized %d times", n)
	}
	if n, _ := s.relay.RunOnce(ctx); n != 1 {
		t.Fatalf("the retried order produced %d events; want 1", n)
	}

	// declined and circuit-open payments store nothing
	if _, err := s.svc.PlaceOrder(ctx, orders.PlaceOrderRequest{OrderID: "big-1", Items: []orders.Item{{SKU: "SKU-A", Qty: 1}}, AmountCents: 5_000_000}); !errors.Is(err, orders.ErrDeclined) {
		t.Fatalf("PlaceOrder with a declined payment: %v; want an error wrapping ErrDeclined", err)
	}
	if _, err := s.svc.GetOrder(ctx, "big-1"); !errors.Is(err, orders.ErrNotFound) {
		t.Fatalf("a declined order was stored")
	}

	// cancel
	if _, err := s.svc.CancelOrder(ctx, "nope"); !errors.Is(err, orders.ErrNotFound) {
		t.Fatalf("CancelOrder of an unknown order: %v; want ErrNotFound", err)
	}
	o, err = s.svc.CancelOrder(ctx, "dup-1")
	if err != nil || o.Status != orders.StatusCancelled {
		t.Fatalf("CancelOrder(dup-1) = %+v, %v", o, err)
	}
	if o, _ := s.svc.GetOrder(ctx, "dup-1"); o.Status != orders.StatusCancelled {
		t.Fatalf("GetOrder after cancel: status %q", o.Status)
	}
	if o, err := s.svc.CancelOrder(ctx, "dup-1"); err != nil || o.Status != orders.StatusCancelled {
		t.Fatalf("cancelling twice = %+v, %v; want the cancelled order, no error", o, err)
	}
	if n, _ := s.relay.RunOnce(ctx); n != 1 {
		t.Fatalf("cancelling an order twice produced %d events; want 1", n)
	}
	zzDrain(t, s.b)
	if st := zzStock(t, s.invDB); st["SKU-C"] != 1000 || st["SKU-A"] != 999 {
		t.Fatalf("stock after placing and cancelling dup-1 (3 C) and placing cf-1 (1 A): %v; want C 1000, A 999", st)
	}

	ps, url := zzProvider(t, payments.Options{})
	ps.SetDown(true)
	open := zzClient(t, orders.ClientConfig{BaseURL: url, MaxAttempts: 1, BaseDelay: time.Millisecond, MaxTokens: 10, TokenRatio: 1,
		Window: 2, MinRequests: 1, FailureRatio: 1, OpenFor: time.Hour, HalfOpenProbes: 1})
	svc2 := orders.NewService(store.New(), open)
	svc2.PlaceOrder(ctx, orders.PlaceOrderRequest{OrderID: "co-1", Items: []orders.Item{{SKU: "SKU-A", Qty: 1}}})
	if _, err := svc2.PlaceOrder(ctx, orders.PlaceOrderRequest{OrderID: "co-2", Items: []orders.Item{{SKU: "SKU-A", Qty: 1}}}); !errors.Is(err, orders.ErrCircuitOpen) {
		t.Fatalf("PlaceOrder with the payments breaker open: %v; want an error wrapping ErrCircuitOpen", err)
	}
}

// ---- consumer ----

func TestZZConsumer(t *testing.T) {
	db := store.New()
	zzSeed(t, db, "SKU-A", "SKU-B")
	c := orders.NewConsumer(db)
	ctx := context.Background()
	handle := func(ev orders.Event) error { return c.Handle(ctx, zzMsg(t, ev)) }
	must := func(err error, what string) {
		t.Helper()
		if err != nil {
			t.Fatalf("Handle(%s): %v", what, err)
		}
	}
	wantStock := func(a, b int, when string) {
		t.Helper()
		if st := zzStock(t, db); st["SKU-A"] != a || st["SKU-B"] != b {
			t.Fatalf("%s: stock %v; want SKU-A %d, SKU-B %d", when, st, a, b)
		}
	}
	placed := orders.Event{EventID: "e1", Type: orders.EventOrderPlaced, SchemaVersion: 2, OrderID: "o1", Seq: 1,
		Items: []orders.Item{{SKU: "SKU-A", Qty: 5}, {SKU: "SKU-B", Qty: 2}}}
	must(handle(placed), "order.placed v2")
	wantStock(995, 998, "after o1 placed (5 A, 2 B)")
	if r := zzReservations(t, db)["o1"]; len(r) != 2 {
		t.Fatalf("reservation for o1: %v; want its two items", r)
	}
	must(handle(placed), "the same order.placed again (a duplicate)")
	wantStock(995, 998, "after a duplicate of o1's order.placed")

	// a v1 event from an old producer, with a field this consumer doesn't know
	raw := []byte(`{"event_id":"e-legacy","type":"order.placed","schema_version":1,"order_id":"o-legacy","seq":1,"sku":"SKU-B","qty":4,"channel":"web"}`)
	must(c.Handle(ctx, broker.Message{ID: "e-legacy", Topic: orders.TopicOrders, Key: "o-legacy", Body: raw, Attempt: 1}), "a schema-1 order.placed")
	wantStock(995, 994, "after a schema-1 order.placed of 4 B")
	if r := zzReservations(t, db)["o-legacy"]; len(r) != 1 || r[0].SKU != "SKU-B" || r[0].Qty != 4 {
		t.Fatalf("reservation for the schema-1 order: %v; want [{SKU-B 4}]", r)
	}

	// cancel after placed
	cancelled := orders.Event{EventID: "e2", Type: orders.EventOrderCancelled, SchemaVersion: 2, OrderID: "o1", Seq: 2}
	must(handle(cancelled), "order.cancelled")
	wantStock(1000, 996, "after o1 cancelled")
	if _, ok := zzReservations(t, db)["o1"]; ok {
		t.Fatalf("o1 is cancelled but its reservation is still there")
	}
	must(handle(placed), "o1's order.placed arriving again after the cancel")
	wantStock(1000, 996, "after a stale order.placed for a cancelled order")

	// cancel overtakes placed
	must(handle(orders.Event{EventID: "e4", Type: orders.EventOrderCancelled, SchemaVersion: 2, OrderID: "o2", Seq: 2}), "order.cancelled before its order.placed")
	must(handle(orders.Event{EventID: "e3", Type: orders.EventOrderPlaced, SchemaVersion: 2, OrderID: "o2", Seq: 1, Items: []orders.Item{{SKU: "SKU-A", Qty: 7}}}), "the late order.placed")
	wantStock(1000, 996, "o2's cancel arrived before its order.placed")
	if _, ok := zzReservations(t, db)["o2"]; ok {
		t.Fatalf("o2 was cancelled (the cancel just arrived first) but stock is reserved for it")
	}

	// a failed commit must be reported, so the broker redelivers
	db.FailCommits(1)
	p3 := orders.Event{EventID: "e5", Type: orders.EventOrderPlaced, SchemaVersion: 2, OrderID: "o3", Seq: 1, Items: []orders.Item{{SKU: "SKU-A", Qty: 1}}}
	if err := handle(p3); err == nil {
		t.Fatalf("Handle returned nil although its transaction failed to commit: the broker treats nil as done, and the event is lost")
	}
	wantStock(1000, 996, "after a failed commit")
	must(handle(p3), "the redelivery")
	wantStock(999, 996, "after the redelivery")

	// concurrent duplicate deliveries
	p4 := orders.Event{EventID: "e6", Type: orders.EventOrderPlaced, SchemaVersion: 2, OrderID: "o4", Seq: 1, Items: []orders.Item{{SKU: "SKU-B", Qty: 10}}}
	var wg sync.WaitGroup
	for range 20 {
		wg.Add(1)
		go func() { defer wg.Done(); handle(p4) }()
	}
	wg.Wait()
	wantStock(999, 986, "after 20 concurrent deliveries of one order.placed (10 B)")
}

// ---- everything at once ----

func TestZZChaos(t *testing.T) {
	for _, seed := range []uint64{1, 7, 42} {
		t.Run(fmt.Sprintf("seed-%d", seed), func(t *testing.T) { zzChaos(t, seed) })
	}
}

func zzChaos(t *testing.T, seed uint64) {
	s := zzWire(t,
		broker.Options{Seed: seed, PublishFailRate: 0.2, PublishAmbiguousRate: 0.2, DuplicateRate: 0.3, MaxDelay: 15 * time.Millisecond},
		payments.Options{Seed: seed, FailRate: 0.2, AmbiguousRate: 0.1})
	s.ordersDB.SetCommitFailureRate(0.1, seed)
	s.invDB.SetCommitFailureRate(0.2, seed+1)
	ctx := context.Background()
	skus := []string{"SKU-A", "SKU-B", "SKU-C"}

	// the relay runs in the background, as it would in production
	stop := make(chan struct{})
	relayDone := make(chan struct{})
	go func() {
		defer close(relayDone)
		for {
			select {
			case <-stop:
				return
			case <-time.After(2 * time.Millisecond):
				s.relay.RunOnce(ctx)
			}
		}
	}()

	var mu sync.Mutex
	want := map[string]int{}
	live := map[string][]orders.Item{}
	var wg sync.WaitGroup
	for w := range 6 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			rng := rand.New(rand.NewPCG(seed, uint64(w)))
			for i := range 25 {
				id := fmt.Sprintf("o-%d-%02d", w, i)
				var items []orders.Item
				for range 1 + rng.IntN(3) {
					items = append(items, orders.Item{SKU: skus[rng.IntN(3)], Qty: 1 + rng.IntN(3)})
				}
				var err error
				for try := 0; try < 40; try++ {
					if _, err = s.svc.PlaceOrder(ctx, orders.PlaceOrderRequest{OrderID: id, Items: items, AmountCents: 1000}); err == nil {
						break
					}
				}
				if err != nil {
					t.Errorf("PlaceOrder(%s) failed 40 times: %v", id, err)
					return
				}
				cancelled := false
				if rng.IntN(3) == 0 {
					for try := 0; try < 40; try++ {
						if _, err = s.svc.CancelOrder(ctx, id); err == nil {
							cancelled = true
							break
						}
					}
				}
				mu.Lock()
				if !cancelled {
					live[id] = items
					for _, it := range items {
						want[it.SKU] += it.Qty
					}
				}
				mu.Unlock()
			}
		}()
	}
	// an old producer still running during the rollout publishes schema-1 events
	for i := range 10 {
		ev := orders.Event{EventID: fmt.Sprintf("legacy-e%d", i), Type: orders.EventOrderPlaced, SchemaVersion: 1, OrderID: fmt.Sprintf("legacy-%d", i), Seq: 1, SKU: "SKU-C", Qty: 2}
		for s.b.Publish(ctx, zzMsg(t, ev)) != nil {
		}
		mu.Lock()
		live[ev.OrderID] = []orders.Item{{SKU: "SKU-C", Qty: 2}}
		want["SKU-C"] += 2
		mu.Unlock()
	}
	wg.Wait()
	if t.Failed() {
		close(stop)
		return
	}
	close(stop)
	<-relayDone
	s.b.SetDown(false)
	zzDrainRelay(t, s.relay)
	zzDrain(t, s.b)

	st := zzStock(t, s.invDB)
	for _, sku := range skus {
		if got := 1000 - st[sku]; got != want[sku] {
			t.Fatalf("seed %d: %s has %d units reserved; the orders that are still placed hold %d. %s", seed, sku, got, want[sku],
				"Lost events, duplicate effects or a cancel applied out of order all show up here")
		}
	}
	res := zzReservations(t, s.invDB)
	var extra, missing []string
	for id := range res {
		if _, ok := live[id]; !ok {
			extra = append(extra, id)
		}
	}
	for id := range live {
		if _, ok := res[id]; !ok {
			missing = append(missing, id)
		}
	}
	sort.Strings(extra)
	sort.Strings(missing)
	if len(extra)+len(missing) > 0 {
		t.Fatalf("seed %d: reservations for cancelled or unknown orders: %v; missing for placed orders: %v", seed, extra, missing)
	}
	for id, n := range s.pay.Authorizations() {
		if n != 1 {
			t.Fatalf("seed %d: order %s was authorized %d times", seed, id, n)
		}
	}
	for id := range live {
		if len(id) > 7 && id[:7] == "legacy-" {
			continue
		}
		if o, err := s.svc.GetOrder(ctx, id); err != nil || o.Status != orders.StatusPlaced {
			t.Fatalf("seed %d: GetOrder(%s) = %+v, %v", seed, id, o, err)
		}
	}
}
GO

race=-race
cc=$(go env CC); cc=${cc%% *}
if [ "$(go env CGO_ENABLED)" != 1 ] || ! command -v "${cc:-gcc}" >/dev/null 2>&1; then
    race=""; info "race detector unavailable (it needs cgo and a C compiler); testing without -race"
fi
info "go test $race (your tests and the verify cases, chaos runs included; about 10 seconds)"
if ! go test $race -count=1 -timeout 240s ./... >"$T/.out" 2>&1; then
    grep -E '^(\s+\S+\.go:[0-9]+:|--- FAIL|FAIL|panic|fatal error|\S+\.go:[0-9]+:[0-9]+:|WARNING: DATA RACE)' "$T/.out" | head -n 40 | sed 's/^/    /' >&2
    fail "go test fails."
fi

pass "orders survive duplicates, reordering, lost acks and failed commits: no lost or doubled effects, the outbox decouples the broker, and the client's budget and breaker behave on schedule."
