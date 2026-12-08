package ledger

// This file is the contract: event types, their schemas, the shapes the store and the read
// model use, and the errors callers test for. It is provided by the course. Don't change it:
// verify.sh writes legacy events in these shapes and reads the read model through them.

import (
	"encoding/json"
	"errors"
)

// Errors callers can test for with errors.Is.
var (
	ErrInvalid            = errors.New("ledger: invalid request")
	ErrNotFound           = errors.New("ledger: not found")
	ErrExists             = errors.New("ledger: already exists")
	ErrConcurrency        = errors.New("ledger: concurrency conflict")
	ErrInsufficientFunds  = errors.New("ledger: insufficient funds")
	ErrClosed             = errors.New("ledger: account closed")
	ErrUnknownSchema      = errors.New("ledger: unknown schema version")
	ErrOutOfOrder         = errors.New("ledger: event out of order")
	ErrSagaFailed         = errors.New("ledger: saga failed and was compensated")
	ErrCompensationFailed = errors.New("ledger: saga compensation failed")
)

// Event types. An account's events all live in one stream, whose ID is the account ID.
const (
	EventAccountOpened  = "account.opened"
	EventMoneyDeposited = "money.deposited"
	EventMoneyWithdrawn = "money.withdrawn"
	EventAccountClosed  = "account.closed"
)

// CurrentSchema is the schema version the current code writes for each event type.
// Older versions are still in the store, written by earlier releases, and are never
// rewritten: they are upcast when read.
var CurrentSchema = map[string]int{
	EventAccountOpened:  2,
	EventMoneyDeposited: 2,
	EventMoneyWithdrawn: 2,
	EventAccountClosed:  1,
}

// Payloads (the Data of an event), by type and schema version.
//
// account.opened
//
//	v1 {"owner": "Ana"}                      every account was in US dollars
//	v2 {"owner": "Ana", "currency": "EUR"}   ISO 4217 code, three upper-case letters
//
// money.deposited, money.withdrawn
//
//	v1 {"amount": 12.34}                     a JSON number of whole currency units, at most
//	                                         two decimal places
//	v2 {"amount_cents": 1234, "op_id": "x"}  integer minor units; op_id optional
//
// account.closed
//
//	v1 {}
type (
	OpenedV1 struct {
		Owner string `json:"owner"`
	}
	OpenedV2 struct {
		Owner    string `json:"owner"`
		Currency string `json:"currency"`
	}
	MoneyV1 struct {
		Amount float64 `json:"amount"`
	}
	MoneyV2 struct {
		AmountCents int64  `json:"amount_cents"`
		OpID        string `json:"op_id,omitempty"`
	}
	ClosedV1 struct{}
)

// NewEvent is an event to append. The store assigns its position.
type NewEvent struct {
	Type          string
	SchemaVersion int
	Data          json.RawMessage
}

// Event is a stored event.
type Event struct {
	StreamID      string
	Version       int   // position in its stream: 1, 2, 3, ...
	GlobalSeq     int64 // position in the whole store: 1, 2, 3, ... in append order
	Type          string
	SchemaVersion int
	Data          json.RawMessage
}

// Account statuses.
const (
	StatusOpen   = "open"
	StatusClosed = "closed"
)

// AccountView is one account in the read model.
type AccountView struct {
	ID           string
	Owner        string
	Currency     string
	Status       string
	BalanceCents int64
	Version      int // the stream version of the last event applied
	Deposits     int // number of money.deposited events applied
	Withdrawals  int // number of money.withdrawn events applied
}

// ReadModel is the query side: what the projection builds from the events.
type ReadModel struct {
	Accounts         map[string]AccountView // by account ID
	TotalsByCurrency map[string]int64       // sum of BalanceCents of every account in that currency
	ByOwner          map[string][]string    // owner -> account IDs, sorted
}
