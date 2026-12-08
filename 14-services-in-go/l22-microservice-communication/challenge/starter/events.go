package orders

// This file is the shared contract between the order service and its consumers: the
// topic, the event format, and the inventory database's two tables. It is provided by
// the course. Don't change it: verify.sh publishes and reads these shapes too.

// TopicOrders is the topic every order event is published to.
const TopicOrders = "orders"

// Event types.
const (
	EventOrderPlaced    = "order.placed"
	EventOrderCancelled = "order.cancelled"
)

// Item is one line of an order.
type Item struct {
	SKU string `json:"sku"`
	Qty int    `json:"qty"`
}

// Event is the JSON body of every message on TopicOrders. The message's ID is the event's
// EventID.
//
// Schema versions. Version 2 (written by the current order service) carries the order's
// lines in Items. Version 1, still written by old order-service pods during a rollout and
// sitting in the topic's backlog, was single-line: SKU and Qty, no Items. Consumers must
// handle both. Consumers ignore fields they don't know.
type Event struct {
	EventID       string `json:"event_id"`
	Type          string `json:"type"`           // EventOrderPlaced or EventOrderCancelled
	SchemaVersion int    `json:"schema_version"` // 1 or 2
	OrderID       string `json:"order_id"`
	// Seq orders the events of one order: 1 for order.placed, 2 for order.cancelled.
	Seq int `json:"seq"`

	Items []Item `json:"items,omitempty"` // schema 2, order.placed
	SKU   string `json:"sku,omitempty"`   // schema 1, order.placed
	Qty   int    `json:"qty,omitempty"`   // schema 1, order.placed
}

// The inventory database (the consumer's own store.DB) has these tables. The consumer may
// add tables of its own.
const (
	// TableStock maps a SKU to the units on hand, as a decimal integer ("1000").
	TableStock = "stock"
	// TableReservations maps an order id to the JSON array of Items reserved for it. A
	// row exists exactly while the order's stock is reserved.
	TableReservations = "reservations"
)
