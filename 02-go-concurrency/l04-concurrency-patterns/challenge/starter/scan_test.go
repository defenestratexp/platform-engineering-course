package scan

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestScanTwo(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/down" {
			w.WriteHeader(http.StatusServiceUnavailable)
		}
	}))
	defer srv.Close()

	res, err := Scan(context.Background(), srv.Client(), []string{srv.URL + "/up", srv.URL + "/down"},
		Options{Concurrency: 2, PerHost: time.Second, Mode: CollectAll})
	if err != nil {
		t.Fatalf("Scan: %v", err)
	}
	if len(res) != 2 || res[0].Endpoint != srv.URL+"/down" || res[0].Status != 503 || res[0].Healthy ||
		res[1].Status != 200 || !res[1].Healthy {
		t.Errorf("Scan = %+v; want /down (503, unhealthy) then /up (200, healthy)", res)
	}
}
