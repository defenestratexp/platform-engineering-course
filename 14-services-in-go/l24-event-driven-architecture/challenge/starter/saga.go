package ledger

import "context"

// Step is one step of a saga: an action and, optionally, the compensation that
// semantically undoes it.
type Step struct {
	Name       string
	Action     func(ctx context.Context) error
	Compensate func(ctx context.Context) error // nil: nothing to undo
}

// Saga statuses, as reported by Orchestrator.Status.
const (
	SagaRunning     = "running"
	SagaCompleted   = "completed"
	SagaCompensated = "compensated"
	SagaFailed      = "failed" // a compensation failed: needs a human
)

// Orchestrator runs sagas and remembers their outcome. Safe for concurrent use.
type Orchestrator struct {
	// TODO
}

// NewOrchestrator returns an orchestrator that tries each compensation up to
// maxCompensationAttempts times (values below 1 mean 1).
func NewOrchestrator(maxCompensationAttempts int) *Orchestrator {
	return &Orchestrator{}
}

// Run runs a saga. See the contract.
func (o *Orchestrator) Run(ctx context.Context, sagaID string, steps []Step) error {
	return errTODO
}

// Status returns the saga's status, or "" if no saga with that ID has been run.
func (o *Orchestrator) Status(sagaID string) string {
	return ""
}

// Clearing is the outside settlement system a transfer reports to.
type Clearing interface {
	Settle(ctx context.Context, transferID string, cents int64) error
}

// Transfer moves cents between two accounts as a saga run by o. See the contract.
func Transfer(ctx context.Context, o *Orchestrator, svc *Service, clr Clearing, transferID, from, to string, cents int64) error {
	return errTODO
}
