package ledger

import "context"

// Account is the aggregate's state, rebuilt from its stream.
type Account struct {
	ID           string
	Owner        string
	Currency     string
	Status       string
	BalanceCents int64
	Version      int // the version of the last event in the stream
}

// LoadAccount rebuilds an account from its stream. ErrNotFound if the stream is empty.
func LoadAccount(ctx context.Context, store *Store, id string) (Account, error) {
	return Account{}, errTODO
}

// Service handles commands for accounts. Safe for concurrent use.
type Service struct {
	// TODO
}

// NewService returns a service that keeps accounts in store.
func NewService(store *Store) *Service {
	return &Service{}
}

// Open opens a new account. See the contract.
func (s *Service) Open(ctx context.Context, id, owner, currency string) error {
	return errTODO
}

// Deposit adds cents to an account. See the contract.
func (s *Service) Deposit(ctx context.Context, id string, cents int64, opID string) error {
	return errTODO
}

// Withdraw takes cents from an account. See the contract.
func (s *Service) Withdraw(ctx context.Context, id string, cents int64, opID string) error {
	return errTODO
}

// Close closes an account with a zero balance. See the contract.
func (s *Service) Close(ctx context.Context, id string) error {
	return errTODO
}
