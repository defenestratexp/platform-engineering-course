#!/usr/bin/env bash
# Grades the inventory service in work/. Everything runs on a temporary copy, so your files
# are never changed:
#   1. the starter's inventory_test.go is put back (put your own tests in other files)
#   2. the module (including cmd/) must build, gofmt -l must list nothing, and go vet must
#      be clean
#   3. hidden tests, written below as an external test package (inventory_test), check the
#      API's behaviour, then run a load phase: 16 clients send the production request mix
#      for 3 seconds. Every request must get an answer within 3s (no deadlock), the stock
#      and audit numbers must add up afterwards, and the goroutine count read from
#      /debug/goroutines must come back to where it was before the load
#   4. go test -race must pass (the race detector is required for this module)
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
export GOTOOLCHAIN=local

cc=$(go env CC); cc=${cc%% *}
if [ "$(go env CGO_ENABLED)" != 1 ] || ! command -v "${cc:-gcc}" >/dev/null 2>&1; then
    unrunnable "this module needs the race detector, which needs cgo (CGO_ENABLED=1) and a C compiler such as gcc."
fi

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/src" && cp -R "$W/." "$T/src/"
cp "$DRILL_DIR/starter/inventory_test.go" "$T/src/"
cd "$T/src"
show() { sed 's/^/    /' "$1" | head -n "${2:-25}" >&2; }

info "go build, gofmt, go vet"
go build ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "the module does not build."; }
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')(run gofmt -w)"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }

cat > "$T/src/zz_verify_test.go" <<'GO'
package inventory_test

import (
	"encoding/json"
	"fmt"
	"io"
	"math/rand/v2"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"example.com/inventory"
)

func get(t *testing.T, c *http.Client, url string) (int, string) {
	t.Helper()
	resp, err := c.Get(url)
	if err != nil {
		t.Fatalf("GET %s: %v", url, err)
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(resp.Body)
	return resp.StatusCode, string(b)
}

// goroutines reads /debug/goroutines over a fresh connection each time, so every reading
// carries the same overhead.
func goroutines(t *testing.T, base string) int {
	t.Helper()
	c := &http.Client{Timeout: 5 * time.Second, Transport: &http.Transport{DisableKeepAlives: true}}
	_, body := get(t, c, base+"/debug/goroutines")
	n, err := strconv.Atoi(strings.TrimSpace(body))
	if err != nil {
		t.Fatalf("/debug/goroutines returned %q; want a number", body)
	}
	return n
}

// settled polls /debug/goroutines until it is at most limit, for up to d.
func settled(t *testing.T, base string, limit int, d time.Duration) int {
	t.Helper()
	n := goroutines(t, base)
	for deadline := time.Now().Add(d); n > limit && time.Now().Before(deadline); {
		time.Sleep(100 * time.Millisecond)
		n = goroutines(t, base)
	}
	return n
}

func TestVerifyAPI(t *testing.T) {
	srv := httptest.NewServer(inventory.New().Handler())
	defer srv.Close()
	c := &http.Client{Timeout: 5 * time.Second}

	code, body := get(t, c, srv.URL+"/lookup?id=42")
	var it inventory.Item
	if code != 200 || json.Unmarshal([]byte(body), &it) != nil || it.ID != 42 || it.Name != "item-42" {
		t.Errorf("GET /lookup?id=42 = %d %q; want 200 {\"id\":42,\"name\":\"item-42\"}", code, body)
	}
	start := time.Now()
	if code, _ := get(t, c, srv.URL+"/lookup?id=40"); code != 504 {
		t.Errorf("GET /lookup?id=40 (an archived item, 200ms in the catalog) = %d; want 504", code)
	}
	if el := time.Since(start); el > 150*time.Millisecond {
		t.Errorf("GET /lookup?id=40 took %v; the lookup timeout is 50ms", el.Round(time.Millisecond))
	}
	if code, _ := get(t, c, srv.URL+"/lookup?id=abc"); code != 400 {
		t.Errorf("GET /lookup?id=abc = %d; want 400", code)
	}
	post := func(q string) int {
		resp, err := c.Post(srv.URL+"/transfer?"+q, "", nil)
		if err != nil {
			t.Fatalf("POST /transfer?%s: %v", q, err)
		}
		resp.Body.Close()
		return resp.StatusCode
	}
	if code := post("from=ams&to=sfo&n=5"); code != 200 {
		t.Errorf("a valid transfer = %d; want 200", code)
	}
	if code := post("from=ams&to=mars&n=5"); code != 404 {
		t.Errorf("a transfer to an unknown warehouse = %d; want 404", code)
	}
	if code := post("from=ams&to=sfo&n=99999"); code != 409 {
		t.Errorf("a transfer of more than the stock = %d; want 409", code)
	}
	_, body = get(t, c, srv.URL+"/report")
	var r inventory.Report
	if json.Unmarshal([]byte(body), &r) != nil || r.Total != 10000 || r.Transfers != 1 || r.Stock["sfo"] != 1005 {
		t.Errorf("GET /report = %s; want total 10000, 1 transfer, sfo 1005", body)
	}
}

func TestVerifyUnderLoad(t *testing.T) {
	srv := httptest.NewServer(inventory.New().Handler())
	c := &http.Client{Timeout: 3 * time.Second, Transport: &http.Transport{MaxIdleConnsPerHost: 32}}

	// Warm up, then take the baseline.
	for i := range 20 {
		get(t, c, fmt.Sprintf("%s/lookup?id=%d", srv.URL, i*5+1))
	}
	c.CloseIdleConnections()
	time.Sleep(200 * time.Millisecond)
	before := goroutines(t, srv.URL)

	var lookups, okTransfers, hung atomic.Int64
	var hungMu sync.Mutex
	var hungRoutes []string
	var wg sync.WaitGroup
	stop := time.Now().Add(3 * time.Second)
	for range 16 {
		wg.Go(func() {
			for i := 0; time.Now().Before(stop); i++ {
				var resp *http.Response
				var err error
				route := ""
				switch p := rand.IntN(10); {
				case p < 4:
					route = "GET /lookup"
					lookups.Add(1)
					resp, err = c.Get(fmt.Sprintf("%s/lookup?id=%d", srv.URL, rand.IntN(1000)))
				case p < 7:
					route = "POST /transfer"
					a, b := inventory.Warehouses[rand.IntN(10)], inventory.Warehouses[rand.IntN(10)]
					resp, err = c.Post(fmt.Sprintf("%s/transfer?from=%s&to=%s&n=1", srv.URL, a, b), "", nil)
				case p < 9:
					route = "GET /report"
					resp, err = c.Get(srv.URL + "/report")
				default:
					route = "GET /stats"
					resp, err = c.Get(srv.URL + "/stats")
				}
				if err != nil {
					hung.Add(1)
					hungMu.Lock()
					hungRoutes = append(hungRoutes, route)
					hungMu.Unlock()
					return // this client is stuck; the others carry on
				}
				io.Copy(io.Discard, resp.Body)
				resp.Body.Close()
				if route == "POST /transfer" && resp.StatusCode == 200 {
					okTransfers.Add(1)
				}
			}
		})
	}
	wg.Wait()
	if n := hung.Load(); n > 0 {
		// Don't call srv.Close: it would wait forever for the stuck handlers.
		t.Fatalf("under load, %d request(s) got no answer within 3s (%v): the server is deadlocked. "+
			"Reproduce it with cmd/load, then read a goroutine dump (/debug/pprof/goroutine?debug=2) and look at what each stuck goroutine is waiting for.",
			n, hungRoutes)
	}
	defer srv.Close()

	_, body := get(t, c, srv.URL+"/report")
	var r inventory.Report
	if err := json.Unmarshal([]byte(body), &r); err != nil {
		t.Fatalf("GET /report after the load: %v (%q)", err, body)
	}
	if r.Total != 10000 {
		t.Errorf("after the load, total stock is %d; transfers only move stock, so it must stay 10000", r.Total)
	}
	if int64(r.Transfers) != okTransfers.Load() {
		t.Errorf("the audit log holds %d transfers, but %d transfers got 200", r.Transfers, okTransfers.Load())
	}
	_, body = get(t, c, srv.URL+"/stats")
	var hits map[string]int
	if err := json.Unmarshal([]byte(body), &hits); err != nil {
		t.Fatalf("GET /stats: %v (%q)", err, body)
	}
	if int64(hits["/lookup"]) < lookups.Load()+20 {
		t.Errorf("/stats counts %d lookups, but %d were sent; the counter is losing updates", hits["/lookup"], lookups.Load()+20)
	}

	c.CloseIdleConnections()
	after := settled(t, srv.URL, before+5, 3*time.Second)
	t.Logf("goroutines: %d before the load, %d after", before, after)
	if after > before+5 {
		t.Errorf("the server had %d goroutines before the load and %d three seconds after it ended: goroutines are leaking. "+
			"Compare /debug/pprof/goroutine?debug=1 before and after a load run to see where they are parked.", before, after)
	}
}
GO

info "go test -race (your tests, the starter's tests, and the hidden tests; the load phase takes about 10 seconds)"
if ! go test -race -count=1 -timeout 120s ./... >"$T/.out" 2>&1; then
    if grep -qE '^panic: |^fatal error: ' "$T/.out"; then
        grep -m1 -A12 -E '^panic: |^fatal error: ' "$T/.out" | sed 's/^/    /' >&2
        fail "the service crashed under test (see above)."
    fi
    grep -E '^(\s+\S+\.go:[0-9]+:|--- FAIL|FAIL|WARNING: DATA RACE)' "$T/.out" | awk '!seen[$0]++' | head -n 30 | sed 's/^/    /' >&2
    grep -q 'WARNING: DATA RACE' "$T/.out" && grep -m1 -A16 'WARNING: DATA RACE' "$T/.out" | sed 's/^/    /' >&2
    fail "go test fails."
fi

pass "the service survives the production request mix: no deadlock, no goroutine leak, no data race, and the numbers add up."
