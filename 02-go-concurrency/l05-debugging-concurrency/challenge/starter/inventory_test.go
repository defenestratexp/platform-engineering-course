package inventory

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestTransferAndReport(t *testing.T) {
	s := New()
	if err := s.Transfer("ams", "sfo", 10); err != nil {
		t.Fatal(err)
	}
	if err := s.Transfer("ams", "nowhere", 1); err != ErrNotFound {
		t.Errorf("unknown warehouse: %v", err)
	}
	if err := s.Transfer("ams", "sfo", 5000); err != ErrInsufficient {
		t.Errorf("too many units: %v", err)
	}
	r := s.Report()
	if r.Total != 10000 || r.Transfers != 1 || r.Stock["sfo"] != 1010 {
		t.Errorf("Report = %+v", r)
	}
}

func TestLookup(t *testing.T) {
	srv := httptest.NewServer(New().Handler())
	defer srv.Close()
	resp, err := http.Get(srv.URL + "/lookup?id=7")
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != 200 {
		t.Errorf("GET /lookup?id=7: %s", resp.Status)
	}
}
