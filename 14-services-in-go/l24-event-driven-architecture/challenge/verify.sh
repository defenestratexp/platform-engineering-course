#!/usr/bin/env bash
# Grades the ledger in work/. Everything runs on a temporary copy, offline, standard
# library only:
#   1. go build, gofmt, go vet; the course's events.go must be unchanged
#   2. tests, written below, are added as an external test package (ledger_test). They use
#      only the exported API and check outcomes: which concurrent appends win and which get
#      a conflict, balances under concurrent commands, upcast values, the read model built
#      incrementally (per-stream order, streams interleaved, duplicates, several
#      goroutines) against the same model rebuilt by replay, and which saga steps and
#      compensations ran, in which order, on each failure path.
#   3. go test must pass (with the race detector when cgo is available)
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
export GOTOOLCHAIN=local GOPROXY=off GOFLAGS=

cmp -s "$DRILL_DIR/starter/events.go" "$W/events.go" \
    || fail "work/events.go differs from starter/events.go. It's the contract, not the exercise: copy it back."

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
package ledger_test

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"hash/fnv"
	"math/rand/v2"
	"reflect"
	"slices"
	"sort"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"example.com/ledger"
)

var bg = context.Background()

func zzEv(t *testing.T, typ string, schema int, v any) ledger.NewEvent {
	t.Helper()
	b, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	return ledger.NewEvent{Type: typ, SchemaVersion: schema, Data: b}
}

func zzRaw(typ string, schema int, raw string) ledger.NewEvent {
	return ledger.NewEvent{Type: typ, SchemaVersion: schema, Data: json.RawMessage(raw)}
}

func zzAll(t *testing.T, s *ledger.Store) []ledger.Event {
	t.Helper()
	evs, err := s.ReadAll(bg, 0, 0)
	if err != nil {
		t.Fatalf("ReadAll(0, 0): %v", err)
	}
	return evs
}

// ---- the store ----

func TestZZStoreBasics(t *testing.T) {
	s := ledger.NewStore()
	if _, err := s.Append(bg, "", 0, zzRaw("x", 1, `{}`)); !errors.Is(err, ledger.ErrInvalid) {
		t.Fatalf("Append to an empty stream ID: %v; want ErrInvalid", err)
	}
	if _, err := s.Append(bg, "a", 0); !errors.Is(err, ledger.ErrInvalid) {
		t.Fatalf("Append with no events: %v; want ErrInvalid", err)
	}
	v, err := s.Append(bg, "a", 0, zzRaw("t1", 1, `{"n":1}`), zzRaw("t2", 3, `{"n":2}`))
	if err != nil || v != 2 {
		t.Fatalf("Append 2 events to a new stream = %d, %v; want 2, nil", v, err)
	}
	if _, err := s.Append(bg, "b", 0, zzRaw("t1", 1, `{"n":3}`)); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Append(bg, "a", 0, zzRaw("t1", 1, `{}`)); !errors.Is(err, ledger.ErrConcurrency) {
		t.Fatalf("Append to stream a (version 2) expecting version 0: %v; want ErrConcurrency", err)
	}
	if _, err := s.Append(bg, "a", 3, zzRaw("t1", 1, `{}`)); !errors.Is(err, ledger.ErrConcurrency) {
		t.Fatalf("Append to stream a (version 2) expecting version 3: %v; want ErrConcurrency", err)
	}
	data := json.RawMessage(`{"n":4}`)
	if v, err := s.Append(bg, "a", 2, ledger.NewEvent{Type: "t3", SchemaVersion: 1, Data: data}); err != nil || v != 3 {
		t.Fatalf("Append expecting the right version = %d, %v; want 3, nil", v, err)
	}
	data[1] = 'X' // the caller reuses its buffer: the store must have its own copy
	evs, err := s.Load(bg, "a", 0)
	if err != nil || len(evs) != 3 {
		t.Fatalf("Load(a, 0) = %d events, %v; want 3", len(evs), err)
	}
	for i, e := range evs {
		if e.StreamID != "a" || e.Version != i+1 {
			t.Fatalf("Load(a, 0)[%d] = stream %q version %d", i, e.StreamID, e.Version)
		}
	}
	if evs[1].Type != "t2" || evs[1].SchemaVersion != 3 || string(evs[1].Data) != `{"n":2}` {
		t.Fatalf("an event must come back exactly as stored (type, schema version, data); got %+v", evs[1])
	}
	if string(evs[2].Data) != `{"n":4}` {
		t.Fatalf("event data changed after the caller modified its own slice: %s", evs[2].Data)
	}
	if evs, _ := s.Load(bg, "a", 2); len(evs) != 1 || evs[0].Version != 3 {
		t.Fatalf("Load(a, afterVersion 2) = %+v; want only version 3", evs)
	}
	if evs, err := s.Load(bg, "nope", 0); err != nil || len(evs) != 0 {
		t.Fatalf("Load of an unknown stream = %v, %v; want no events, no error", evs, err)
	}
	all := zzAll(t, s)
	want := []string{"a/1", "a/2", "b/1", "a/3"}
	var got []string
	for i, e := range all {
		got = append(got, fmt.Sprintf("%s/%d", e.StreamID, e.Version))
		if e.GlobalSeq != int64(i+1) {
			t.Fatalf("ReadAll(0,0)[%d].GlobalSeq = %d; want %d (1, 2, 3, ... in append order)", i, e.GlobalSeq, i+1)
		}
	}
	if !slices.Equal(got, want) {
		t.Fatalf("ReadAll order %v; want %v", got, want)
	}
	if page, _ := s.ReadAll(bg, 1, 2); len(page) != 2 || page[0].GlobalSeq != 2 || page[1].GlobalSeq != 3 {
		t.Fatalf("ReadAll(afterSeq 1, limit 2) = %+v; want GlobalSeq 2 and 3", page)
	}
	if page, err := s.ReadAll(bg, 4, 10); err != nil || len(page) != 0 {
		t.Fatalf("ReadAll past the end = %v, %v; want nothing", page, err)
	}
}

func TestZZConcurrentAppends(t *testing.T) {
	s := ledger.NewStore()
	var wins, conflicts, other atomic.Int32
	var otherErr atomic.Value
	var wg sync.WaitGroup
	for i := range 50 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_, err := s.Append(bg, "race", 0, zzRaw("x", 1, fmt.Sprintf(`{"w":%d}`, i)))
			switch {
			case err == nil:
				wins.Add(1)
			case errors.Is(err, ledger.ErrConcurrency):
				conflicts.Add(1)
			default:
				other.Add(1)
				otherErr.Store(err.Error())
			}
		}()
	}
	wg.Wait()
	if other.Load() > 0 {
		t.Fatalf("50 concurrent appends expecting version 0: %d failed with an error that isn't ErrConcurrency, e.g. %v", other.Load(), otherErr.Load())
	}
	if wins.Load() != 1 || conflicts.Load() != 49 {
		t.Fatalf("50 concurrent appends expecting version 0: %d succeeded, %d got ErrConcurrency; want exactly 1 and 49", wins.Load(), conflicts.Load())
	}

	// writers that read the version, append, and retry on conflict: every write lands once
	var readers sync.WaitGroup
	stop := make(chan struct{})
	readers.Add(1)
	go func() { // a reader racing the writers must never see a gap
		defer readers.Done()
		for {
			select {
			case <-stop:
				return
			default:
			}
			evs, _ := s.ReadAll(bg, 0, 0)
			for i, e := range evs {
				if e.GlobalSeq != int64(i+1) {
					t.Errorf("a concurrent ReadAll saw GlobalSeq %d at position %d: a gap", e.GlobalSeq, i+1)
					return
				}
			}
		}
	}()
	for w := range 40 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for {
				evs, err := s.Load(bg, "race", 0)
				if err != nil {
					t.Error(err)
					return
				}
				_, err = s.Append(bg, "race", len(evs), zzRaw("x", 1, fmt.Sprintf(`{"writer":%d}`, w)), zzRaw("y", 1, `{}`))
				if err == nil {
					return
				}
				if !errors.Is(err, ledger.ErrConcurrency) {
					t.Error(err)
					return
				}
			}
		}()
	}
	wg.Wait()
	close(stop)
	readers.Wait()
	evs, _ := s.Load(bg, "race", 0)
	if len(evs) != 81 {
		t.Fatalf("after 1 + 40 retried appends of 2 events: stream has %d events; want 81", len(evs))
	}
	seen := map[string]bool{}
	for i, e := range evs {
		if e.Version != i+1 {
			t.Fatalf("stream versions are not 1..81: position %d has version %d", i+1, e.Version)
		}
		if e.Type == "x" {
			if seen[string(e.Data)] {
				t.Fatalf("event %s was appended twice", e.Data)
			}
			seen[string(e.Data)] = true
		}
		// a multi-event append is atomic: "y" always directly follows its "x"
		if e.Type == "y" && evs[i-1].Type != "x" {
			t.Fatalf("a 2-event append was interleaved with another append at version %d", e.Version)
		}
	}
}

// ---- upcasting ----

func TestZZUpcast(t *testing.T) {
	for _, c := range []struct {
		dollars string
		cents   int64
	}{{"0.29", 29}, {"0.57", 57}, {"1.15", 115}, {"4.35", 435}, {"10.1", 1010}, {"19.99", 1999}, {"7", 700}, {"1234567.89", 123456789}} {
		for _, typ := range []string{ledger.EventMoneyDeposited, ledger.EventMoneyWithdrawn} {
			in := ledger.Event{StreamID: "s", Version: 4, GlobalSeq: 9, Type: typ, SchemaVersion: 1, Data: json.RawMessage(`{"amount":` + c.dollars + `}`)}
			out, err := ledger.Upcast(in)
			if err != nil {
				t.Fatalf("Upcast(%s v1 amount %s): %v", typ, c.dollars, err)
			}
			var d ledger.MoneyV2
			if out.SchemaVersion != 2 || json.Unmarshal(out.Data, &d) != nil || d.AmountCents != c.cents {
				t.Fatalf("Upcast(%s v1 {\"amount\": %s}) = schema %d, %s; want schema 2 with amount_cents %d", typ, c.dollars, out.SchemaVersion, out.Data, c.cents)
			}
			if out.StreamID != "s" || out.Version != 4 || out.GlobalSeq != 9 || out.Type != typ {
				t.Fatalf("Upcast changed the event's position or type: %+v", out)
			}
		}
	}
	out, err := ledger.Upcast(ledger.Event{StreamID: "s", Version: 1, Type: ledger.EventAccountOpened, SchemaVersion: 1, Data: json.RawMessage(`{"owner":"Ana","nickname":"A"}`)})
	var o ledger.OpenedV2
	if err != nil || out.SchemaVersion != 2 || json.Unmarshal(out.Data, &o) != nil || o.Owner != "Ana" || o.Currency != "USD" {
		t.Fatalf("Upcast(account.opened v1 {owner Ana}) = %+v (%s), %v; want v2 with owner Ana, currency USD", out, out.Data, err)
	}
	cur := ledger.Event{StreamID: "s", Version: 2, Type: ledger.EventMoneyDeposited, SchemaVersion: 2, Data: json.RawMessage(`{"amount_cents":5,"op_id":"k"}`)}
	if out, err := ledger.Upcast(cur); err != nil || !reflect.DeepEqual(out, cur) {
		t.Fatalf("Upcast of a current-version event = %+v, %v; want it unchanged", out, err)
	}
	closed := ledger.Event{StreamID: "s", Version: 3, Type: ledger.EventAccountClosed, SchemaVersion: 1, Data: json.RawMessage(`{}`)}
	if out, err := ledger.Upcast(closed); err != nil || !reflect.DeepEqual(out, closed) {
		t.Fatalf("Upcast of account.closed v1 (current) = %+v, %v; want it unchanged", out, err)
	}
	future := ledger.Event{StreamID: "s", Version: 2, Type: "loyalty.points.added", SchemaVersion: 7, Data: json.RawMessage(`{}`)}
	if out, err := ledger.Upcast(future); err != nil || !reflect.DeepEqual(out, future) {
		t.Fatalf("Upcast of an event type this code doesn't know = %+v, %v; want it unchanged, no error (tolerant reader)", out, err)
	}
	for _, sv := range []int{0, 3, 9} {
		if _, err := ledger.Upcast(ledger.Event{Type: ledger.EventMoneyDeposited, SchemaVersion: sv, Data: json.RawMessage(`{}`)}); !errors.Is(err, ledger.ErrUnknownSchema) {
			t.Fatalf("Upcast of money.deposited schema %d: %v; want ErrUnknownSchema", sv, err)
		}
	}
}

// ---- the aggregate ----

func TestZZAccountCommands(t *testing.T) {
	s := ledger.NewStore()
	svc := ledger.NewService(s)
	if _, err := ledger.LoadAccount(bg, s, "a1"); !errors.Is(err, ledger.ErrNotFound) {
		t.Fatalf("LoadAccount of an unknown account: %v; want ErrNotFound", err)
	}
	for name, args := range map[string][3]string{"no id": {"", "Ana", "EUR"}, "no owner": {"x", "", "EUR"}, "currency eur": {"x", "Ana", "eur"}, "currency EURO": {"x", "Ana", "EURO"}, "currency E1R": {"x", "Ana", "E1R"}} {
		if err := svc.Open(bg, args[0], args[1], args[2]); !errors.Is(err, ledger.ErrInvalid) {
			t.Fatalf("Open with %s: %v; want ErrInvalid", name, err)
		}
	}
	if err := svc.Open(bg, "a1", "Ana", "EUR"); err != nil {
		t.Fatalf("Open: %v", err)
	}
	if err := svc.Open(bg, "a1", "Bo", "USD"); !errors.Is(err, ledger.ErrExists) {
		t.Fatalf("Open of an existing account: %v; want ErrExists", err)
	}
	must := func(err error, what string) {
		t.Helper()
		if err != nil {
			t.Fatalf("%s: %v", what, err)
		}
	}
	must(svc.Deposit(bg, "a1", 1000, ""), "Deposit 1000")
	must(svc.Deposit(bg, "a1", 250, "op-1"), "Deposit 250 op-1")
	must(svc.Deposit(bg, "a1", 250, "op-1"), "Deposit 250 op-1 again")
	must(svc.Withdraw(bg, "a1", 300, ""), "Withdraw 300")
	if err := svc.Withdraw(bg, "a1", 5000, ""); !errors.Is(err, ledger.ErrInsufficientFunds) {
		t.Fatalf("Withdraw more than the balance: %v; want ErrInsufficientFunds", err)
	}
	for _, c := range []int64{0, -5} {
		if err := svc.Deposit(bg, "a1", c, ""); !errors.Is(err, ledger.ErrInvalid) {
			t.Fatalf("Deposit %d: %v; want ErrInvalid", c, err)
		}
		if err := svc.Withdraw(bg, "a1", c, ""); !errors.Is(err, ledger.ErrInvalid) {
			t.Fatalf("Withdraw %d: %v; want ErrInvalid", c, err)
		}
	}
	if err := svc.Deposit(bg, "zz", 5, ""); !errors.Is(err, ledger.ErrNotFound) {
		t.Fatalf("Deposit to an unknown account: %v; want ErrNotFound", err)
	}
	a, err := ledger.LoadAccount(bg, s, "a1")
	if err != nil || a.ID != "a1" || a.Owner != "Ana" || a.Currency != "EUR" || a.Status != ledger.StatusOpen || a.BalanceCents != 950 || a.Version != 4 {
		t.Fatalf("LoadAccount after open, +1000, +250, +250 (same op id), -300 = %+v, %v; want balance 950 at version 4 (the repeated op id adds no event)", a, err)
	}
	evs, _ := s.Load(bg, "a1", 0)
	for _, e := range evs {
		if e.SchemaVersion != ledger.CurrentSchema[e.Type] {
			t.Fatalf("the service wrote %s with schema %d; new events use the current schema (%d)", e.Type, e.SchemaVersion, ledger.CurrentSchema[e.Type])
		}
	}
	if err := svc.Close(bg, "a1"); !errors.Is(err, ledger.ErrInvalid) {
		t.Fatalf("Close with a balance of 950: %v; want ErrInvalid", err)
	}
	must(svc.Withdraw(bg, "a1", 950, "drain"), "Withdraw 950")
	must(svc.Close(bg, "a1"), "Close")
	must(svc.Close(bg, "a1"), "Close again")
	if err := svc.Deposit(bg, "a1", 5, ""); !errors.Is(err, ledger.ErrClosed) {
		t.Fatalf("Deposit to a closed account: %v; want ErrClosed", err)
	}
	if err := svc.Withdraw(bg, "a1", 950, "drain"); err != nil {
		t.Fatalf("repeating an op id already in the stream, after the account closed: %v; want nil (it already happened)", err)
	}
	if a, _ := ledger.LoadAccount(bg, s, "a1"); a.Status != ledger.StatusClosed || a.Version != 6 {
		t.Fatalf("after closing twice: %+v; want closed at version 6 (one close event)", a)
	}

	// an account written by an older release, read by this one
	_, err = s.Append(bg, "old", 0,
		zzRaw(ledger.EventAccountOpened, 1, `{"owner":"Cy"}`),
		zzRaw(ledger.EventMoneyDeposited, 1, `{"amount":0.29}`),
		zzRaw(ledger.EventMoneyDeposited, 1, `{"amount":1.15}`),
		zzRaw(ledger.EventMoneyWithdrawn, 1, `{"amount":0.57}`))
	if err != nil {
		t.Fatal(err)
	}
	must(svc.Deposit(bg, "old", 100, ""), "Deposit to a schema-1 account")
	if a, err := ledger.LoadAccount(bg, s, "old"); err != nil || a.Currency != "USD" || a.BalanceCents != 29+115-57+100 || a.Version != 5 {
		t.Fatalf("LoadAccount of a schema-1 stream + one new deposit = %+v, %v; want USD, balance %d, version 5", a, err, 29+115-57+100)
	}
	if evs, _ := s.Load(bg, "old", 0); evs[1].SchemaVersion != 1 || string(evs[1].Data) != `{"amount":0.29}` {
		t.Fatalf("stored schema-1 events must never be rewritten; the store now holds %+v", evs[1])
	}
}

func TestZZConcurrentCommands(t *testing.T) {
	s := ledger.NewStore()
	svc := ledger.NewService(s)
	var opens atomic.Int32
	var wg sync.WaitGroup
	for range 10 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			err := svc.Open(bg, "c1", "Dee", "GBP")
			if err == nil {
				opens.Add(1)
			} else if !errors.Is(err, ledger.ErrExists) {
				t.Errorf("concurrent Open: %v; want nil or ErrExists", err)
			}
		}()
	}
	wg.Wait()
	if opens.Load() != 1 {
		t.Fatalf("10 concurrent Opens of one account: %d succeeded; want exactly 1", opens.Load())
	}
	if err := svc.Deposit(bg, "c1", 500, ""); err != nil {
		t.Fatal(err)
	}
	var ok, short atomic.Int32
	for range 20 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			err := svc.Withdraw(bg, "c1", 100, "")
			switch {
			case err == nil:
				ok.Add(1)
			case errors.Is(err, ledger.ErrInsufficientFunds):
				short.Add(1)
			default:
				t.Errorf("concurrent Withdraw: %v (a version conflict must be retried: reload, decide again, append)", err)
			}
		}()
	}
	wg.Wait()
	a, _ := ledger.LoadAccount(bg, s, "c1")
	if ok.Load() != 5 || short.Load() != 15 || a.BalanceCents != 0 {
		t.Fatalf("20 concurrent withdrawals of 100 from 500: %d succeeded, %d insufficient, balance %d; want 5, 15, 0", ok.Load(), short.Load(), a.BalanceCents)
	}
	for i := range 30 {
		wg.Add(2)
		go func() { defer wg.Done(); svc.Deposit(bg, "c1", 1, fmt.Sprintf("d-%d", i)) }()
		go func() { defer wg.Done(); svc.Deposit(bg, "c1", 10, "same-op") }()
	}
	wg.Wait()
	if a, _ := ledger.LoadAccount(bg, s, "c1"); a.BalanceCents != 40 {
		t.Fatalf("30 distinct deposits of 1 plus 30 concurrent deposits of 10 with one op id: balance %d; want 40", a.BalanceCents)
	}
}

// ---- the projection ----

func zzNorm(rm ledger.ReadModel) ledger.ReadModel {
	out := ledger.ReadModel{Accounts: map[string]ledger.AccountView{}, TotalsByCurrency: map[string]int64{}, ByOwner: map[string][]string{}}
	for k, v := range rm.Accounts {
		out.Accounts[k] = v
	}
	for k, v := range rm.TotalsByCurrency {
		out.TotalsByCurrency[k] = v
	}
	for k, v := range rm.ByOwner {
		out.ByOwner[k] = append([]string{}, v...)
	}
	return out
}

func zzDiff(a, b ledger.ReadModel) string {
	a, b = zzNorm(a), zzNorm(b)
	var ids []string
	for id := range a.Accounts {
		ids = append(ids, id)
	}
	for id := range b.Accounts {
		if _, ok := a.Accounts[id]; !ok {
			ids = append(ids, id)
		}
	}
	sort.Strings(ids)
	for _, id := range ids {
		if a.Accounts[id] != b.Accounts[id] {
			return fmt.Sprintf("account %s: %+v vs %+v", id, a.Accounts[id], b.Accounts[id])
		}
	}
	if !reflect.DeepEqual(a.TotalsByCurrency, b.TotalsByCurrency) {
		return fmt.Sprintf("TotalsByCurrency: %v vs %v", a.TotalsByCurrency, b.TotalsByCurrency)
	}
	if !reflect.DeepEqual(a.ByOwner, b.ByOwner) {
		return fmt.Sprintf("ByOwner: %v vs %v", a.ByOwner, b.ByOwner)
	}
	return ""
}

func TestZZProjectionRules(t *testing.T) {
	s := ledger.NewStore()
	if _, err := s.Append(bg, "p1", 0,
		zzRaw(ledger.EventAccountOpened, 2, `{"owner":"Eve","currency":"EUR"}`),
		zzRaw(ledger.EventMoneyDeposited, 2, `{"amount_cents":700}`),
		zzRaw(ledger.EventMoneyWithdrawn, 1, `{"amount":0.29}`),
		zzRaw("loyalty.points.added", 1, `{"points":3}`),
		zzRaw(ledger.EventMoneyDeposited, 1, `{"amount":1.15}`)); err != nil {
		t.Fatal(err)
	}
	evs := zzAll(t, s)
	p := ledger.NewProjection()
	if rm := p.ReadModel(); len(rm.Accounts) != 0 || rm.Accounts == nil || rm.TotalsByCurrency == nil || rm.ByOwner == nil {
		t.Fatalf("an empty projection's ReadModel must have empty, non-nil maps; got %+v", rm)
	}
	if err := p.Apply(evs[0]); err != nil {
		t.Fatalf("Apply(v1): %v", err)
	}
	if err := p.Apply(evs[2]); !errors.Is(err, ledger.ErrOutOfOrder) {
		t.Fatalf("Apply(v3) straight after v1: %v; want ErrOutOfOrder (v2 is missing)", err)
	}
	if v := p.ReadModel().Accounts["p1"]; v.Version != 1 || v.BalanceCents != 0 {
		t.Fatalf("a refused event must leave the read model alone; p1 is %+v", v)
	}
	for _, e := range evs[1:] {
		if err := p.Apply(e); err != nil {
			t.Fatalf("Apply(%s v%d): %v", e.Type, e.Version, err)
		}
	}
	if err := p.Apply(evs[1]); err != nil {
		t.Fatalf("Apply of an already-applied event (a duplicate): %v; want nil, ignored", err)
	}
	want := ledger.AccountView{ID: "p1", Owner: "Eve", Currency: "EUR", Status: ledger.StatusOpen, BalanceCents: 700 - 29 + 115, Version: 5, Deposits: 2, Withdrawals: 1}
	rm := p.ReadModel()
	if rm.Accounts["p1"] != want {
		t.Fatalf("after open, +700, -0.29 (v1), an unknown event type, +1.15 (v1) and a duplicate: %+v; want %+v", rm.Accounts["p1"], want)
	}
	if rm.TotalsByCurrency["EUR"] != want.BalanceCents || !slices.Equal(rm.ByOwner["Eve"], []string{"p1"}) {
		t.Fatalf("totals %v, owners %v", rm.TotalsByCurrency, rm.ByOwner)
	}
	rm.Accounts["p1"] = ledger.AccountView{}
	rm.ByOwner["Eve"][0] = "mutated"
	if p.ReadModel().Accounts["p1"] != want || p.ReadModel().ByOwner["Eve"][0] != "p1" {
		t.Fatalf("ReadModel must return a copy: changing the returned maps changed the projection")
	}
}

type zzClearing struct {
	mu    sync.Mutex
	fail  map[string]bool
	calls map[string]int
}

func (c *zzClearing) Settle(_ context.Context, id string, _ int64) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.calls == nil {
		c.calls = map[string]int{}
	}
	c.calls[id]++
	if c.fail[id] {
		return errors.New("clearing: rejected")
	}
	return nil
}

func TestZZReplayEquivalence(t *testing.T) {
	for _, seed := range []uint64{3, 11, 2026} {
		t.Run(fmt.Sprintf("seed-%d", seed), func(t *testing.T) { zzReplay(t, seed) })
	}
}

func zzReplay(t *testing.T, seed uint64) {
	s := ledger.NewStore()
	svc := ledger.NewService(s)
	orch := ledger.NewOrchestrator(3)
	clr := &zzClearing{fail: map[string]bool{}}
	owners := []string{"ana", "ben", "cy", "dee", "eve", "fay"}
	var ids []string
	for i := range 24 {
		id := fmt.Sprintf("acc-%02d", i)
		cur := []string{"EUR", "USD"}[i%2]
		if err := svc.Open(bg, id, owners[i%len(owners)], cur); err != nil {
			t.Fatal(err)
		}
		if err := svc.Deposit(bg, id, 10_000, "seed"); err != nil {
			t.Fatal(err)
		}
		ids = append(ids, id)
	}
	// legacy streams from the previous release
	for i := range 4 {
		_, err := s.Append(bg, fmt.Sprintf("legacy-%d", i), 0,
			zzRaw(ledger.EventAccountOpened, 1, fmt.Sprintf(`{"owner":"%s"}`, owners[i])),
			zzRaw(ledger.EventMoneyDeposited, 1, `{"amount":4.35}`),
			zzRaw(ledger.EventMoneyWithdrawn, 1, `{"amount":0.57}`))
		if err != nil {
			t.Fatal(err)
		}
	}
	var wg sync.WaitGroup
	for w := range 8 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			rng := rand.New(rand.NewPCG(seed, uint64(w)))
			for i := range 60 {
				a, b := ids[rng.IntN(len(ids))], ids[rng.IntN(len(ids))]
				switch rng.IntN(5) {
				case 0:
					svc.Deposit(bg, a, int64(1+rng.IntN(500)), "")
				case 1:
					svc.Withdraw(bg, a, int64(1+rng.IntN(800)), "")
				case 2, 3:
					if a != b && a[len(a)-1]%2 == b[len(b)-1]%2 { // same currency
						tid := fmt.Sprintf("t-%d-%d", w, i)
						if rng.IntN(6) == 0 {
							clr.mu.Lock()
							clr.fail[tid] = true
							clr.mu.Unlock()
						}
						ledger.Transfer(bg, orch, svc, clr, tid, a, b, int64(1+rng.IntN(300)))
					}
				case 4:
					if rng.IntN(10) == 0 {
						acc, _ := ledger.LoadAccount(bg, s, a)
						if acc.BalanceCents > 0 && svc.Withdraw(bg, a, acc.BalanceCents, fmt.Sprintf("drain-%d-%d", w, i)) == nil {
							svc.Close(bg, a)
						}
					}
				}
			}
		}()
	}
	wg.Wait()

	// 1. replay twice: the same model, and the store is untouched
	before := len(zzAll(t, s))
	rm1, err := ledger.Rebuild(bg, s)
	if err != nil {
		t.Fatalf("Rebuild: %v", err)
	}
	rm2, _ := ledger.Rebuild(bg, s)
	if d := zzDiff(rm1, rm2); d != "" {
		t.Fatalf("two rebuilds of the same store differ: %s", d)
	}
	if after := len(zzAll(t, s)); after != before {
		t.Fatalf("Rebuild changed the store (%d events before, %d after)", before, after)
	}

	// 2. the rebuilt model agrees with the aggregates
	streams := map[string]bool{}
	for _, e := range zzAll(t, s) {
		streams[e.StreamID] = true
	}
	var totals = map[string]int64{}
	for id := range streams {
		a, err := ledger.LoadAccount(bg, s, id)
		if err != nil {
			t.Fatalf("LoadAccount(%s): %v", id, err)
		}
		v := rm1.Accounts[id]
		if v.Owner != a.Owner || v.Currency != a.Currency || v.Status != a.Status || v.BalanceCents != a.BalanceCents || v.Version != a.Version {
			t.Fatalf("seed %d: read model %+v disagrees with the aggregate %+v", seed, v, a)
		}
		if a.BalanceCents < 0 {
			t.Fatalf("seed %d: account %s has a negative balance %d", seed, id, a.BalanceCents)
		}
		totals[a.Currency] += a.BalanceCents
	}
	if !reflect.DeepEqual(totals, zzNorm(rm1).TotalsByCurrency) {
		t.Fatalf("seed %d: TotalsByCurrency %v; the accounts add up to %v", seed, rm1.TotalsByCurrency, totals)
	}

	// 3. incremental: partitioned by stream, each partition in order on its own goroutine,
	//    partitions interleaved, with duplicates redelivered late
	evs := zzAll(t, s)
	const parts = 4
	byPart := make([][]ledger.Event, parts)
	for _, e := range evs {
		h := fnv.New32a()
		h.Write([]byte(e.StreamID))
		byPart[h.Sum32()%parts] = append(byPart[h.Sum32()%parts], e)
	}
	for round := range 3 {
		p := ledger.NewProjection()
		var pw sync.WaitGroup
		for i, part := range byPart {
			pw.Add(1)
			go func() {
				defer pw.Done()
				rng := rand.New(rand.NewPCG(seed+uint64(round), uint64(i)))
				for j, e := range part {
					if err := p.Apply(e); err != nil {
						t.Errorf("partition %d: Apply(%s v%d): %v", i, e.StreamID, e.Version, err)
						return
					}
					if j > 0 && rng.IntN(4) == 0 { // a redelivered, older event
						if err := p.Apply(part[rng.IntN(j)]); err != nil {
							t.Errorf("partition %d: Apply of a duplicate: %v", i, err)
							return
						}
					}
					if rng.IntN(20) == 0 {
						time.Sleep(time.Duration(rng.IntN(300)) * time.Microsecond)
					}
				}
			}()
		}
		pw.Wait()
		if t.Failed() {
			return
		}
		if d := zzDiff(p.ReadModel(), rm1); d != "" {
			t.Fatalf("seed %d round %d: the read model built incrementally (each stream in order, streams interleaved across partitions, duplicates) differs from the replay: %s. A projection's checkpoint must be per stream, not one global position", seed, round, d)
		}
	}
}

// ---- the saga ----

type zzRec struct {
	mu  sync.Mutex
	log []string
}

func (r *zzRec) add(s string) { r.mu.Lock(); r.log = append(r.log, s); r.mu.Unlock() }
func (r *zzRec) get() []string { r.mu.Lock(); defer r.mu.Unlock(); return append([]string{}, r.log...) }

func zzSteps(r *zzRec, failAt string, compFails map[string]int) []ledger.Step {
	var steps []ledger.Step
	for _, n := range []string{"A", "B", "C", "D"} {
		steps = append(steps, ledger.Step{
			Name: n,
			Action: func(ctx context.Context) error {
				r.add("do " + n)
				if n == failAt {
					return errors.New("boom at " + n)
				}
				return nil
			},
			Compensate: func(ctx context.Context) error {
				r.add("undo " + n)
				if compFails[n] > 0 {
					compFails[n]--
					return errors.New("undo failed")
				}
				return nil
			},
		})
	}
	return steps
}

func TestZZSaga(t *testing.T) {
	o := ledger.NewOrchestrator(3)
	r := &zzRec{}
	if err := o.Run(bg, "ok", zzSteps(r, "", nil)); err != nil || o.Status("ok") != ledger.SagaCompleted {
		t.Fatalf("a saga whose steps all succeed: %v, status %q", err, o.Status("ok"))
	}
	if got := r.get(); !slices.Equal(got, []string{"do A", "do B", "do C", "do D"}) {
		t.Fatalf("calls %v; want the four actions in order and no compensation", got)
	}
	if err := o.Run(bg, "", nil); !errors.Is(err, ledger.ErrInvalid) {
		t.Fatalf("Run with no saga ID: %v; want ErrInvalid", err)
	}
	if o.Status("never") != "" {
		t.Fatalf("Status of an unknown saga = %q; want \"\"", o.Status("never"))
	}

	r = &zzRec{}
	err := o.Run(bg, "c-fails", zzSteps(r, "C", nil))
	if !errors.Is(err, ledger.ErrSagaFailed) || err == nil || !containsErr(err, "boom at C") {
		t.Fatalf("step C fails: %v; want an error wrapping ErrSagaFailed and the step's own error", err)
	}
	if got := r.get(); !slices.Equal(got, []string{"do A", "do B", "do C", "undo B", "undo A"}) {
		t.Fatalf("step C fails: calls %v; want do A, do B, do C, undo B, undo A (completed steps only, newest first)", got)
	}
	if o.Status("c-fails") != ledger.SagaCompensated {
		t.Fatalf("Status after compensating = %q; want %q", o.Status("c-fails"), ledger.SagaCompensated)
	}

	// finished sagas are not run again
	r = &zzRec{}
	if err := o.Run(bg, "c-fails", zzSteps(r, "", nil)); !errors.Is(err, ledger.ErrSagaFailed) || len(r.get()) != 0 {
		t.Fatalf("running a compensated saga's ID again: %v, calls %v; want its recorded outcome (ErrSagaFailed) and no step run", err, r.get())
	}
	if err := o.Run(bg, "ok", zzSteps(r, "A", nil)); err != nil || len(r.get()) != 0 {
		t.Fatalf("running a completed saga's ID again: %v, calls %v; want nil and no step run", err, r.get())
	}

	// a flaky compensation is retried
	r = &zzRec{}
	err = o.Run(bg, "flaky", zzSteps(r, "D", map[string]int{"B": 2}))
	if !errors.Is(err, ledger.ErrSagaFailed) || errors.Is(err, ledger.ErrCompensationFailed) {
		t.Fatalf("a compensation that fails twice, with 3 attempts allowed: %v; want ErrSagaFailed (it was compensated)", err)
	}
	if got := r.get(); !slices.Equal(got, []string{"do A", "do B", "do C", "do D", "undo C", "undo B", "undo B", "undo B", "undo A"}) {
		t.Fatalf("calls %v; want undo B tried 3 times, then undo A", got)
	}

	// a compensation that never works: stop, report, don't undo earlier steps out of order
	r = &zzRec{}
	err = o.Run(bg, "stuck", zzSteps(r, "C", map[string]int{"B": 99}))
	if !errors.Is(err, ledger.ErrCompensationFailed) {
		t.Fatalf("a compensation that always fails: %v; want ErrCompensationFailed", err)
	}
	if got := r.get(); !slices.Equal(got, []string{"do A", "do B", "do C", "undo B", "undo B", "undo B"}) {
		t.Fatalf("calls %v; want 3 attempts at undo B and then stop (undo A must not run before B is undone)", got)
	}
	if o.Status("stuck") != ledger.SagaFailed {
		t.Fatalf("Status = %q; want %q", o.Status("stuck"), ledger.SagaFailed)
	}

	// steps without a compensation are skipped; the first step failing compensates nothing
	r = &zzRec{}
	steps := zzSteps(r, "C", nil)
	steps[1].Compensate = nil
	o.Run(bg, "nil-comp", steps)
	if got := r.get(); !slices.Equal(got, []string{"do A", "do B", "do C", "undo A"}) {
		t.Fatalf("B has no compensation: calls %v; want do A, do B, do C, undo A", got)
	}
	r = &zzRec{}
	o.Run(bg, "first", zzSteps(r, "A", nil))
	if got := r.get(); !slices.Equal(got, []string{"do A"}) {
		t.Fatalf("the first step fails: calls %v; want only do A", got)
	}

	// the caller's context is cancelled mid-saga: compensation still runs, on a live context
	ctx, cancel := context.WithCancel(bg)
	r = &zzRec{}
	var compCtxErr error = errors.New("compensation never ran")
	cs := []ledger.Step{
		{Name: "A", Action: func(context.Context) error { r.add("do A"); return nil },
			Compensate: func(c context.Context) error { r.add("undo A"); compCtxErr = c.Err(); return c.Err() }},
		{Name: "B", Action: func(c context.Context) error { r.add("do B"); cancel(); return c.Err() }},
		{Name: "C", Action: func(context.Context) error { r.add("do C"); return nil }},
	}
	err = o.Run(ctx, "cancelled", cs)
	if !errors.Is(err, ledger.ErrSagaFailed) || compCtxErr != nil {
		t.Fatalf("the request's context was cancelled during step B: %v, compensation saw ctx error %v; want ErrSagaFailed, and the compensation run with a context that isn't cancelled (context.WithoutCancel)", err, compCtxErr)
	}
	if got := r.get(); !slices.Equal(got, []string{"do A", "do B", "undo A"}) {
		t.Fatalf("calls %v; want do A, do B, undo A", got)
	}

	// the same ID run twice at once: one runs, the other is refused
	o2 := ledger.NewOrchestrator(1)
	release := make(chan struct{})
	started := make(chan struct{})
	var once sync.Once
	slow := []ledger.Step{{Name: "slow", Action: func(context.Context) error { once.Do(func() { close(started) }); <-release; return nil }}}
	done := make(chan error)
	go func() { done <- o2.Run(bg, "dup", slow) }()
	<-started
	if o2.Status("dup") != ledger.SagaRunning {
		t.Fatalf("Status while running = %q; want %q", o2.Status("dup"), ledger.SagaRunning)
	}
	if err := o2.Run(bg, "dup", slow); !errors.Is(err, ledger.ErrConcurrency) {
		t.Fatalf("running a saga ID that is already running: %v; want ErrConcurrency", err)
	}
	close(release)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}

func containsErr(err error, msg string) bool {
	for e := err; e != nil; {
		if e.Error() == msg {
			return true
		}
		switch u := e.(type) {
		case interface{ Unwrap() []error }:
			for _, x := range u.Unwrap() {
				if containsErr(x, msg) {
					return true
				}
			}
			return false
		case interface{ Unwrap() error }:
			e = u.Unwrap()
		default:
			return false
		}
	}
	return false
}

func TestZZTransfer(t *testing.T) {
	s := ledger.NewStore()
	svc := ledger.NewService(s)
	o := ledger.NewOrchestrator(3)
	clr := &zzClearing{fail: map[string]bool{"t-clr": true}}
	for _, id := range []string{"x", "y", "z"} {
		if err := svc.Open(bg, id, "Gus", "EUR"); err != nil {
			t.Fatal(err)
		}
	}
	svc.Deposit(bg, "x", 1000, "")
	svc.Close(bg, "z")
	bal := func() [3]int64 {
		var out [3]int64
		for i, id := range []string{"x", "y", "z"} {
			a, _ := ledger.LoadAccount(bg, s, id)
			out[i] = a.BalanceCents
		}
		return out
	}
	for name, c := range map[string]struct {
		id, from, to string
		cents        int64
	}{"zero": {"t-0", "x", "y", 0}, "same account": {"t-s", "x", "x", 5}, "no id": {"", "x", "y", 5}} {
		if err := ledger.Transfer(bg, o, svc, clr, c.id, c.from, c.to, c.cents); !errors.Is(err, ledger.ErrInvalid) {
			t.Fatalf("Transfer with %s: %v; want ErrInvalid", name, err)
		}
	}
	if err := ledger.Transfer(bg, o, svc, clr, "t-ok", "x", "y", 300); err != nil || bal() != [3]int64{700, 300, 0} {
		t.Fatalf("Transfer 300 x->y: %v, balances %v; want nil, [700 300 0]", err, bal())
	}
	if err := ledger.Transfer(bg, o, svc, clr, "t-ok", "x", "y", 300); err != nil || bal() != [3]int64{700, 300, 0} {
		t.Fatalf("the same transfer again: %v, balances %v; want nil and nothing moved twice", err, bal())
	}
	err := ledger.Transfer(bg, o, svc, clr, "t-closed", "x", "z", 200)
	if !errors.Is(err, ledger.ErrSagaFailed) || !errors.Is(err, ledger.ErrClosed) || bal() != [3]int64{700, 300, 0} {
		t.Fatalf("Transfer to a closed account: %v, balances %v; want ErrSagaFailed wrapping ErrClosed, and x refunded: [700 300 0]", err, bal())
	}
	err = ledger.Transfer(bg, o, svc, clr, "t-clr", "y", "x", 100)
	if !errors.Is(err, ledger.ErrSagaFailed) || bal() != [3]int64{700, 300, 0} {
		t.Fatalf("Transfer whose settlement fails: %v, balances %v; want ErrSagaFailed and both accounts restored: [700 300 0]", err, bal())
	}
	clr.mu.Lock()
	clr.fail["t-clr"] = false
	clr.mu.Unlock()
	if err := ledger.Transfer(bg, o, svc, clr, "t-clr", "y", "x", 100); !errors.Is(err, ledger.ErrSagaFailed) || bal() != [3]int64{700, 300, 0} {
		t.Fatalf("retrying a compensated transfer's ID after clearing recovers: %v, balances %v; want its recorded failure and nothing moved (a compensated saga is finished)", err, bal())
	}
	err = ledger.Transfer(bg, o, svc, clr, "t-big", "y", "x", 5000)
	if !errors.Is(err, ledger.ErrSagaFailed) || !errors.Is(err, ledger.ErrInsufficientFunds) || bal() != [3]int64{700, 300, 0} {
		t.Fatalf("Transfer more than the balance: %v, balances %v", err, bal())
	}
	rm, err := ledger.Rebuild(bg, s)
	if err != nil || rm.Accounts["x"].BalanceCents != 700 || rm.Accounts["y"].BalanceCents != 300 || rm.TotalsByCurrency["EUR"] != 1000 {
		t.Fatalf("read model after the transfers: %+v, %v", rm, err)
	}
	// concurrent transfers out of one account never overdraw it
	var wg sync.WaitGroup
	for i := range 20 {
		wg.Add(1)
		go func() { defer wg.Done(); ledger.Transfer(bg, o, svc, clr, fmt.Sprintf("c-%d", i), "x", "y", 100) }()
	}
	wg.Wait()
	if b := bal(); b != [3]int64{0, 1000, 0} {
		t.Fatalf("20 concurrent transfers of 100 from x (700): balances %v; want [0 1000 0]", b)
	}
}
GO

race=-race
cc=$(go env CC); cc=${cc%% *}
if [ "$(go env CGO_ENABLED)" != 1 ] || ! command -v "${cc:-gcc}" >/dev/null 2>&1; then
    race=""; info "race detector unavailable (it needs cgo and a C compiler); testing without -race"
fi
info "go test $race (your tests and the verify cases; about 15 seconds)"
if ! go test $race -count=1 -timeout 240s ./... >"$T/.out" 2>&1; then
    grep -E '^(\s+\S+\.go:[0-9]+:|--- FAIL|FAIL|panic|fatal error|\S+\.go:[0-9]+:[0-9]+:|WARNING: DATA RACE)' "$T/.out" | head -n 40 | sed 's/^/    /' >&2
    fail "go test fails."
fi

pass "conflicting appends are refused, commands retry on conflict, old events upcast, the projection matches a replay under interleaving and duplicates, and sagas compensate in order."
