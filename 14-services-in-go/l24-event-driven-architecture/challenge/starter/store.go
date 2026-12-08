// Package ledger is an event-sourced account service: an append-only event store, the
// account aggregate, an upcaster for old event schemas, a projection that builds the read
// model, and an orchestrated saga for transfers. The contract is in ../README.md.
//
// Keep every exported name and signature in store.go, account.go, upcast.go,
// projection.go and saga.go: verify.sh builds against them. Add anything else you like.
// Standard library only. events.go belongs to the course: don't change it.
package ledger

import (
	"context"
	"errors"
)

var errTODO = errors.New("not implemented")

// Store is an append-only event store holding many streams. Safe for concurrent use.
type Store struct {
	// TODO
}

// NewStore returns an empty store.
func NewStore() *Store {
	return &Store{}
}

// Append appends events to a stream if, and only if, the stream's current version is
// expectedVersion (0 for a stream with no events). See the contract.
func (s *Store) Append(ctx context.Context, streamID string, expectedVersion int, events ...NewEvent) (int, error) {
	return 0, errTODO
}

// Load returns the stream's events with Version > afterVersion, oldest first, exactly as
// stored.
func (s *Store) Load(ctx context.Context, streamID string, afterVersion int) ([]Event, error) {
	return nil, errTODO
}

// ReadAll returns events from every stream with GlobalSeq > afterSeq, in GlobalSeq order,
// at most limit of them (limit <= 0: all), exactly as stored.
func (s *Store) ReadAll(ctx context.Context, afterSeq int64, limit int) ([]Event, error) {
	return nil, errTODO
}
