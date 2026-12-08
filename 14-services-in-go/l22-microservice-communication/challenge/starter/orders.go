// Package orders is the order service: it takes orders, authorizes payment, and tells the
// rest of the system through events; and it holds the inventory side's consumer of those
// events. The contract is in ../README.md.
//
// Keep every exported name and signature in this file and in client.go: verify.sh builds
// against them. Standard library and this module's sim/ packages only.
package orders

import (
	"context"
	"errors"

	"example.com/orders/sim/broker"
	"example.com/orders/sim/store"
)

// Errors callers can test for with errors.Is.
var (
	ErrNotFound = errors.New("orders: not found")
	ErrInvalid  = errors.New("orders: invalid request")
)

var errTODO = errors.New("not implemented")

// Order statuses.
const (
	StatusPlaced    = "placed"
	StatusCancelled = "cancelled"
)

// Order is an order as the order service stores it.
type Order struct {
	ID          string `json:"id"`
	Items       []Item `json:"items"`
	AmountCents int64  `json:"amount_cents"`
	Status      string `json:"status"`
}

// PlaceOrderRequest asks for a new order. OrderID is chosen by the caller and makes the
// request idempotent: placing the same OrderID twice places one order.
type PlaceOrderRequest struct {
	OrderID     string
	Items       []Item
	AmountCents int64
}

// Service is the order service. It owns db (the orders database).
type Service struct {
	// TODO
}

// NewService returns an order service that stores orders in db and authorizes payments
// with payments.
func NewService(db *store.DB, payments *PaymentsClient) *Service {
	return &Service{}
}

// PlaceOrder places an order. See the contract.
func (s *Service) PlaceOrder(ctx context.Context, req PlaceOrderRequest) (Order, error) {
	return Order{}, errTODO
}

// CancelOrder cancels a placed order. See the contract.
func (s *Service) CancelOrder(ctx context.Context, orderID string) (Order, error) {
	return Order{}, errTODO
}

// GetOrder returns an order, or an error wrapping ErrNotFound.
func (s *Service) GetOrder(ctx context.Context, orderID string) (Order, error) {
	return Order{}, errTODO
}

// Relay moves events from the orders database's outbox to the broker.
type Relay struct {
	// TODO
}

// NewRelay returns a relay reading the outbox in db and publishing to b.
func NewRelay(db *store.DB, b *broker.Broker) *Relay {
	return &Relay{}
}

// RunOnce publishes the events waiting in the outbox, oldest first, and returns how many
// it published and marked as sent. See the contract.
func (r *Relay) RunOnce(ctx context.Context) (int, error) {
	return 0, errTODO
}

// Consumer applies order events to the inventory database.
type Consumer struct {
	// TODO
}

// NewConsumer returns a consumer that keeps stock and reservations in db (the inventory
// database: see TableStock and TableReservations).
func NewConsumer(db *store.DB) *Consumer {
	return &Consumer{}
}

// Handle processes one message from TopicOrders; it is a broker.Handler. Returning nil
// acknowledges the message. See the contract.
func (c *Consumer) Handle(ctx context.Context, m broker.Message) error {
	return errTODO
}
