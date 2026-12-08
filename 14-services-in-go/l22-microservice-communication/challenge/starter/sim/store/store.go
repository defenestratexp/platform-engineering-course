// Package store is an in-memory database with transactions, standing in for a service's
// own SQL database. Provided by the course: don't edit it.
//
// A database is a set of tables; a table maps string keys to byte values. Update runs a
// function in a transaction: everything it writes is applied atomically when it returns
// nil and the commit succeeds, and nothing is applied otherwise. Transactions run one at
// a time (serializable). FailCommits and SetCommitFailureRate make commits fail on
// purpose, the way a real database fails: after your function has run.
//
// Don't call Update or View from inside a transaction (it deadlocks), and don't do slow
// work (network calls) inside one: it holds every other transaction up.
package store

import (
	"errors"
	"math/rand/v2"
	"sort"
	"sync"
)

// ErrCommitFailed is returned by Update when an injected failure aborts the commit.
var ErrCommitFailed = errors.New("store: commit failed (injected)")

// ErrReadOnly is returned by writes inside View.
var ErrReadOnly = errors.New("store: write in a read-only transaction")

// DB is an in-memory transactional key-value database. The zero value is not usable;
// call New.
type DB struct {
	mu       sync.Mutex
	tables   map[string]map[string][]byte
	failNext int
	failRate float64
	rng      *rand.Rand
}

// New returns an empty database.
func New() *DB {
	return &DB{tables: map[string]map[string][]byte{}, rng: rand.New(rand.NewPCG(1, 2))}
}

// FailCommits makes the next n commits fail with ErrCommitFailed.
func (db *DB) FailCommits(n int) {
	db.mu.Lock()
	db.failNext = n
	db.mu.Unlock()
}

// SetCommitFailureRate makes each commit fail with probability p (0 turns it off),
// using a random source seeded with seed.
func (db *DB) SetCommitFailureRate(p float64, seed uint64) {
	db.mu.Lock()
	db.failRate = p
	db.rng = rand.New(rand.NewPCG(seed, seed^0x9e3779b97f4a7c15))
	db.mu.Unlock()
}

// Tx is a transaction. It is valid only inside the function passed to Update or View.
type Tx struct {
	db       *DB
	readOnly bool
	writes   map[string]map[string][]byte // nil value = delete
	err      error
}

// Update runs fn in a read-write transaction. If fn returns an error, nothing is applied
// and Update returns that error. Otherwise the writes are committed atomically, unless an
// injected failure aborts the commit, in which case nothing is applied and Update returns
// ErrCommitFailed.
func (db *DB) Update(fn func(tx *Tx) error) error {
	db.mu.Lock()
	defer db.mu.Unlock()
	tx := &Tx{db: db, writes: map[string]map[string][]byte{}}
	if err := fn(tx); err != nil {
		return err
	}
	if tx.err != nil {
		return tx.err
	}
	if db.failNext > 0 {
		db.failNext--
		return ErrCommitFailed
	}
	if db.failRate > 0 && db.rng.Float64() < db.failRate {
		return ErrCommitFailed
	}
	for table, rows := range tx.writes {
		t := db.tables[table]
		if t == nil {
			t = map[string][]byte{}
			db.tables[table] = t
		}
		for k, v := range rows {
			if v == nil {
				delete(t, k)
			} else {
				t[k] = v
			}
		}
	}
	return nil
}

// View runs fn in a read-only transaction. Writes inside it fail with ErrReadOnly.
func (db *DB) View(fn func(tx *Tx) error) error {
	db.mu.Lock()
	defer db.mu.Unlock()
	tx := &Tx{db: db, readOnly: true}
	if err := fn(tx); err != nil {
		return err
	}
	return tx.err
}

// Get returns a copy of the value stored under key, as this transaction sees it.
func (tx *Tx) Get(table, key string) ([]byte, bool) {
	if rows, ok := tx.writes[table]; ok {
		if v, ok := rows[key]; ok {
			if v == nil {
				return nil, false
			}
			return append([]byte(nil), v...), true
		}
	}
	v, ok := tx.db.tables[table][key]
	if !ok {
		return nil, false
	}
	return append([]byte(nil), v...), true
}

// Put stores a copy of val under key. A nil val stores an empty value.
func (tx *Tx) Put(table, key string, val []byte) {
	if tx.readOnly {
		tx.err = ErrReadOnly
		return
	}
	if tx.writes[table] == nil {
		tx.writes[table] = map[string][]byte{}
	}
	tx.writes[table][key] = append([]byte{}, val...)
}

// Delete removes key from table.
func (tx *Tx) Delete(table, key string) {
	if tx.readOnly {
		tx.err = ErrReadOnly
		return
	}
	if tx.writes[table] == nil {
		tx.writes[table] = map[string][]byte{}
	}
	tx.writes[table][key] = nil
}

// Keys returns the table's keys in ascending order, as this transaction sees them.
func (tx *Tx) Keys(table string) []string {
	seen := map[string]bool{}
	for k := range tx.db.tables[table] {
		seen[k] = true
	}
	for k, v := range tx.writes[table] {
		seen[k] = v != nil
	}
	var out []string
	for k, ok := range seen {
		if ok {
			out = append(out, k)
		}
	}
	sort.Strings(out)
	return out
}
