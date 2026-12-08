// Package broker is an in-memory message broker with at-least-once delivery, standing in
// for Kafka, RabbitMQ, SQS or Pub/Sub. Provided by the course: don't edit it.
//
// It behaves the way real brokers do on a bad day, as much as you ask it to:
//
//   - Publish can fail outright (nothing stored), or fail ambiguously: the message is
//     stored and will be delivered, but Publish still returns an error, as when the
//     acknowledgement is lost on the way back.
//   - Every message is delivered at least once. A handler that returns an error gets the
//     message again later (Attempt goes up). After MaxAttempts failed deliveries the
//     message goes to the dead-letter list instead.
//   - Some messages are delivered again after they were acknowledged (duplicates).
//   - Deliveries are delayed by a random amount, so a message can overtake one
//     published before it, and two deliveries of the same message can run at once.
//     Handlers run concurrently.
package broker

import (
	"context"
	"errors"
	"math/rand/v2"
	"sync"
	"time"
)

// Errors returned by Publish.
var (
	ErrUnavailable    = errors.New("broker: unavailable")
	ErrPublishFailed  = errors.New("broker: publish failed")
	ErrPublishTimeout = errors.New("broker: publish timed out (the message may or may not have been stored)")
)

// Message is one message. Publishers set ID, Topic, Key and Body; the broker sets Attempt.
type Message struct {
	ID      string // set by the publisher; kept on redeliveries and duplicates
	Topic   string
	Key     string // a partition key; this broker does not use it for ordering
	Body    []byte
	Attempt int // 1 on the first delivery of this copy, then 2, 3, ...
}

// Options sets the broker's behaviour. The zero value is a well-behaved broker.
type Options struct {
	Seed                 uint64        // random source for every chaos decision
	PublishFailRate      float64       // chance Publish fails and stores nothing
	PublishAmbiguousRate float64       // chance Publish stores the message but returns ErrPublishTimeout
	DuplicateRate        float64       // chance an acknowledged message is delivered once more
	MaxDelay             time.Duration // each delivery waits a random 0..MaxDelay (reordering)
	RedeliveryDelay      time.Duration // wait before redelivering after a handler error (default 5ms)
	MaxAttempts          int           // failed deliveries before dead-lettering (default 25)
}

// Handler processes one message. Returning nil acknowledges it; an error asks for a
// redelivery.
type Handler func(ctx context.Context, m Message) error

// Stats counts what the broker did.
type Stats struct {
	Published, Delivered, Acked, Redelivered, Duplicated, DeadLettered int
}

// Broker is safe for concurrent use.
type Broker struct {
	opts     Options
	mu       sync.Mutex
	rng      *rand.Rand
	down     bool
	subs     map[string][]Handler
	inflight sync.WaitGroup
	pending  int
	dead     []Message
	stats    Stats
	ctx      context.Context
	cancel   context.CancelFunc
}

// New returns a broker.
func New(opts Options) *Broker {
	if opts.RedeliveryDelay <= 0 {
		opts.RedeliveryDelay = 5 * time.Millisecond
	}
	if opts.MaxAttempts <= 0 {
		opts.MaxAttempts = 25
	}
	ctx, cancel := context.WithCancel(context.Background())
	return &Broker{opts: opts, rng: rand.New(rand.NewPCG(opts.Seed, opts.Seed^0xda3e39cb94b95bdb)),
		subs: map[string][]Handler{}, ctx: ctx, cancel: cancel}
}

// Subscribe registers h for topic. Every message published to the topic afterwards is
// delivered to every handler subscribed to it (each subscriber is its own consumer group).
func (b *Broker) Subscribe(topic string, h Handler) {
	b.mu.Lock()
	b.subs[topic] = append(b.subs[topic], h)
	b.mu.Unlock()
}

// SetDown makes every Publish fail with ErrUnavailable until SetDown(false).
func (b *Broker) SetDown(down bool) {
	b.mu.Lock()
	b.down = down
	b.mu.Unlock()
}

func (b *Broker) chance(p float64) bool {
	return p > 0 && b.rng.Float64() < p
}

func (b *Broker) delay() time.Duration {
	if b.opts.MaxDelay <= 0 {
		return 0
	}
	return time.Duration(b.rng.Int64N(int64(b.opts.MaxDelay) + 1))
}

// Publish stores m for delivery to the topic's subscribers. It honours ctx only before
// the message is stored.
func (b *Broker) Publish(ctx context.Context, m Message) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.down {
		return ErrUnavailable
	}
	if b.chance(b.opts.PublishFailRate) {
		return ErrPublishFailed
	}
	m.Body = append([]byte(nil), m.Body...)
	b.stats.Published++
	for _, h := range b.subs[m.Topic] {
		b.schedule(h, m, 1, b.delay())
	}
	if b.chance(b.opts.PublishAmbiguousRate) {
		return ErrPublishTimeout
	}
	return nil
}

// schedule delivers one copy of m to h after d. Called with b.mu held.
func (b *Broker) schedule(h Handler, m Message, attempt int, d time.Duration) {
	b.pending++
	b.inflight.Add(1)
	go func() {
		defer b.inflight.Done()
		select {
		case <-time.After(d):
		case <-b.ctx.Done():
			b.mu.Lock()
			b.pending--
			b.mu.Unlock()
			return
		}
		c := m
		c.Body = append([]byte(nil), m.Body...)
		c.Attempt = attempt
		err := func() (err error) {
			defer func() {
				if r := recover(); r != nil {
					err = errors.New("handler panicked")
				}
			}()
			return h(b.ctx, c)
		}()
		b.mu.Lock()
		defer b.mu.Unlock()
		b.pending--
		b.stats.Delivered++
		switch {
		case err != nil && attempt >= b.opts.MaxAttempts:
			b.stats.DeadLettered++
			b.dead = append(b.dead, c)
		case err != nil:
			b.stats.Redelivered++
			b.schedule(h, m, attempt+1, b.opts.RedeliveryDelay+b.delay())
		default:
			b.stats.Acked++
			if attempt < 1000 && b.chance(b.opts.DuplicateRate) {
				b.stats.Duplicated++
				b.schedule(h, m, 1, b.delay()+b.delay())
			}
		}
	}()
}

// Drain waits until every message published so far (with its redeliveries and
// duplicates) has been acknowledged or dead-lettered, or ctx ends.
func (b *Broker) Drain(ctx context.Context) error {
	for {
		b.mu.Lock()
		n := b.pending
		b.mu.Unlock()
		if n == 0 {
			return nil
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(2 * time.Millisecond):
		}
	}
}

// Close stops all deliveries and waits for running handlers to return.
func (b *Broker) Close() {
	b.cancel()
	b.inflight.Wait()
}

// DeadLetters returns the messages that failed MaxAttempts times.
func (b *Broker) DeadLetters() []Message {
	b.mu.Lock()
	defer b.mu.Unlock()
	return append([]Message(nil), b.dead...)
}

// Stats returns the counters.
func (b *Broker) Stats() Stats {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.stats
}
