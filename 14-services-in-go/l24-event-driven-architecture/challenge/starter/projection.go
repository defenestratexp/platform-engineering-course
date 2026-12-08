package ledger

import "context"

// Projection builds the read model from events, incrementally. Safe for concurrent use.
type Projection struct {
	// TODO
}

// NewProjection returns a projection with an empty read model.
func NewProjection() *Projection {
	return &Projection{}
}

// Apply applies one event. See the contract.
func (p *Projection) Apply(e Event) error {
	return errTODO
}

// ReadModel returns a copy of the current read model.
func (p *Projection) ReadModel() ReadModel {
	return ReadModel{}
}

// Rebuild builds the read model from scratch by replaying every event in the store.
func Rebuild(ctx context.Context, store *Store) (ReadModel, error) {
	return ReadModel{}, errTODO
}
