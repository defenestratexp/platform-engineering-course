package inventory

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/pprof"
	"runtime"
	"strconv"
	"time"
)

// Handler returns the service's HTTP API:
//
//	GET  /lookup?id=N                 200 {"id":N,"name":"item-N"}; 400 bad id; 504 if the
//	                                  catalog takes longer than the lookup timeout (50ms)
//	POST /transfer?from=A&to=B&n=K    200; 404 unknown warehouse; 409 not enough stock
//	GET  /report                      200 Report as JSON
//	GET  /stats                       200 {"/lookup": N, ...}: requests served per route
//	                                  (anything else is counted under "other")
//	GET  /debug/goroutines            200 the number of goroutines, as plain text
//	     /debug/pprof/...             the standard net/http/pprof handlers
func (s *Service) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /lookup", s.lookup)
	mux.HandleFunc("POST /transfer", s.transfer)
	mux.HandleFunc("GET /report", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, s.Report())
	})
	mux.HandleFunc("GET /stats", func(w http.ResponseWriter, r *http.Request) {
		out := map[string]int{}
		for route, n := range s.hits {
			out[route] = *n
		}
		writeJSON(w, out)
	})
	mux.HandleFunc("GET /debug/goroutines", func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprintln(w, runtime.NumGoroutine())
	})
	mux.HandleFunc("/debug/pprof/", pprof.Index)
	mux.HandleFunc("/debug/pprof/cmdline", pprof.Cmdline)
	mux.HandleFunc("/debug/pprof/profile", pprof.Profile)
	mux.HandleFunc("/debug/pprof/symbol", pprof.Symbol)
	mux.HandleFunc("/debug/pprof/trace", pprof.Trace)
	return s.count(mux)
}

// count tallies requests per route for /stats.
func (s *Service) count(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		n, ok := s.hits[r.URL.Path]
		if !ok {
			n = s.hits["other"]
		}
		*n++
		next.ServeHTTP(w, r)
	})
}

func (s *Service) lookup(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.Atoi(r.URL.Query().Get("id"))
	if err != nil || id < 0 {
		http.Error(w, "bad id", http.StatusBadRequest)
		return
	}
	type result struct {
		item Item
		err  error
	}
	ch := make(chan result)
	go func() {
		it, err := catalog(id)
		ch <- result{it, err}
	}()
	select {
	case res := <-ch:
		if res.err != nil {
			http.Error(w, res.err.Error(), http.StatusBadGateway)
			return
		}
		writeJSON(w, res.item)
	case <-time.After(s.lookupTimeout):
		http.Error(w, "catalog timeout", http.StatusGatewayTimeout)
	}
}

func (s *Service) transfer(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	n, err := strconv.Atoi(q.Get("n"))
	if err != nil {
		http.Error(w, "bad n", http.StatusBadRequest)
		return
	}
	switch err := s.Transfer(q.Get("from"), q.Get("to"), n); {
	case errors.Is(err, ErrNotFound):
		http.Error(w, err.Error(), http.StatusNotFound)
	case errors.Is(err, ErrInsufficient):
		http.Error(w, err.Error(), http.StatusConflict)
	case err != nil:
		http.Error(w, err.Error(), http.StatusInternalServerError)
	default:
		fmt.Fprintln(w, "ok")
	}
}

func writeJSON(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(v)
}
