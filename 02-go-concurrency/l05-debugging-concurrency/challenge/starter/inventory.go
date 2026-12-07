// Package inventory is a small stock service: look items up in a slow catalog backend,
// move stock between warehouses, and report totals. It is the service behind the ticket in
// the challenge README.
package inventory

import (
	"fmt"
	"maps"
	"slices"
	"sync"
	"time"
)

// Item is a catalog entry.
type Item struct {
	ID   int    `json:"id"`
	Name string `json:"name"`
}

// Service holds the stock levels and the audit log of transfers. Create it with New.
type Service struct {
	lookupTimeout time.Duration

	stockMu sync.Mutex
	stock   map[string]int // warehouse -> units

	auditMu sync.Mutex
	audit   []string // one line per completed transfer

	hits map[string]*int // requests per route, for /stats; filled in by New, never resized
}

// Warehouses are the names New stocks, 1000 units each.
var Warehouses = []string{"ams", "fra", "iad", "lhr", "nrt", "ord", "sfo", "sin", "syd", "gru"}

// New returns a service with every warehouse holding 1000 units.
func New() *Service {
	s := &Service{
		lookupTimeout: 50 * time.Millisecond,
		stock:         map[string]int{},
		hits:          map[string]*int{},
	}
	for _, route := range []string{"/lookup", "/transfer", "/report", "/stats", "other"} {
		s.hits[route] = new(int)
	}
	for _, w := range Warehouses {
		s.stock[w] = 1000
	}
	return s
}

// catalog is the slow backend. Every fifth ID is an archived item that lives in cold
// storage and takes far longer than the lookup timeout.
func catalog(id int) (Item, error) {
	if id%5 == 0 {
		time.Sleep(200 * time.Millisecond)
	} else {
		time.Sleep(2 * time.Millisecond)
	}
	return Item{ID: id, Name: fmt.Sprintf("item-%d", id)}, nil
}

// persist stands in for writing a record to disk.
func persist() { time.Sleep(100 * time.Microsecond) }

// ErrNotFound and ErrInsufficient are returned by Transfer.
var (
	ErrNotFound     = fmt.Errorf("no such warehouse")
	ErrInsufficient = fmt.Errorf("not enough stock")
)

// Transfer moves n units from one warehouse to another and records it in the audit log.
func (s *Service) Transfer(from, to string, n int) error {
	s.stockMu.Lock()
	defer s.stockMu.Unlock()
	if _, ok := s.stock[from]; !ok {
		return ErrNotFound
	}
	if _, ok := s.stock[to]; !ok {
		return ErrNotFound
	}
	if n <= 0 || s.stock[from] < n {
		return ErrInsufficient
	}
	s.stock[from] -= n
	s.stock[to] += n
	persist()

	s.auditMu.Lock()
	s.audit = append(s.audit, fmt.Sprintf("%s -> %s: %d", from, to, n))
	s.auditMu.Unlock()
	return nil
}

// Report is the body of GET /report.
type Report struct {
	Total     int            `json:"total"`
	Transfers int            `json:"transfers"`
	Stock     map[string]int `json:"stock"`
}

// Report returns the stock levels and how many transfers the audit log holds.
func (s *Service) Report() Report {
	s.auditMu.Lock()
	defer s.auditMu.Unlock()
	r := Report{Transfers: len(s.audit), Stock: map[string]int{}}
	persist()

	s.stockMu.Lock()
	defer s.stockMu.Unlock()
	for _, w := range slices.Sorted(maps.Keys(s.stock)) {
		r.Stock[w] = s.stock[w]
		r.Total += s.stock[w]
	}
	return r
}
