// Package alerting validates alerts and dispatches them to a Sender, counting what was sent
// and what failed per host.
package alerting

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http"
	"sync"
)

// Alert is one alert about one check on one host. Severity is 1 (low) to 3 (page someone).
type Alert struct {
	Host     string `json:"host"`
	Check    string `json:"check"`
	Severity int    `json:"severity"`
}

// ValidationError says which field of an Alert is wrong and why.
type ValidationError struct {
	Field  string
	Reason string
}

func (e *ValidationError) Error() string {
	return "invalid alert: " + e.Field + " " + e.Reason
}

// Validate returns nil if a is valid. Otherwise it returns an error whose dynamic type is
// *ValidationError, naming the first bad field: Host and Check must be non-empty, and
// Severity must be 1, 2 or 3.
func Validate(a Alert) error {
	var verr *ValidationError
	switch {
	case a.Host == "":
		verr = &ValidationError{Field: "Host", Reason: "is empty"}
	case a.Check == "":
		verr = &ValidationError{Field: "Check", Reason: "is empty"}
	case a.Severity < 1 || a.Severity > 3:
		verr = &ValidationError{Field: "Severity", Reason: fmt.Sprintf("is %d, want 1-3", a.Severity)}
	}
	return verr
}

// Sender delivers an alert somewhere.
type Sender interface {
	Send(a Alert) error
}

// SenderFunc lets an ordinary function be used as a Sender: SenderFunc(f) is a Sender whose
// Send calls f.
type SenderFunc func(a Alert) error

// Send calls f(a).
func (f *SenderFunc) Send(a Alert) error {
	return (*f)(a)
}

// WebhookSender posts each alert as JSON to URL.
type WebhookSender struct {
	URL    string
	Client *http.Client
}

// Send posts a to the webhook. Any status other than 2xx is an error.
func (w *WebhookSender) Send(a Alert) error {
	body, err := json.Marshal(a)
	if err != nil {
		return err
	}
	resp, err := w.Client.Post(w.URL, "application/json", bytes.NewReader(body))
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode/100 != 2 {
		return fmt.Errorf("webhook returned %s", resp.Status)
	}
	return nil
}

// Counter counts events per key. The zero value is ready to use, and a Counter is safe for
// concurrent use by multiple goroutines. Get on a nil *Counter returns 0.
type Counter struct {
	mu     sync.Mutex
	counts map[string]int
}

// Inc adds one to key's count.
func (c Counter) Inc(key string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.counts == nil {
		c.counts = map[string]int{}
	}
	c.counts[key]++
}

// Get returns key's count.
func (c Counter) Get(key string) int {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.counts[key]
}

// Dispatcher validates alerts, sends the valid ones, and counts the outcome per host.
// It is safe for concurrent use.
type Dispatcher struct {
	sender *WebhookSender
	sent   Counter
	failed Counter
}

// NewDispatcher returns a Dispatcher that delivers through s.
func NewDispatcher(s *WebhookSender) *Dispatcher {
	return &Dispatcher{sender: s}
}

// Dispatch validates a and sends it. An invalid alert is not sent: Dispatch counts it as
// failed and returns Validate's error unchanged. If the Sender fails, Dispatch counts a
// failure and returns an error that wraps the Sender's error. Otherwise it counts a
// success and returns nil.
func (d *Dispatcher) Dispatch(a Alert) error {
	if err := Validate(a); err != nil {
		d.failed.Inc(a.Host)
		return err
	}
	if err := d.sender.Send(a); err != nil {
		d.failed.Inc(a.Host)
		return fmt.Errorf("send %s/%s: %w", a.Host, a.Check, err)
	}
	d.sent.Inc(a.Host)
	return nil
}

// Sent returns how many alerts for host were sent successfully.
func (d *Dispatcher) Sent(host string) int { return d.sent.Get(host) }

// Failed returns how many alerts for host failed validation or sending.
func (d *Dispatcher) Failed(host string) int { return d.failed.Get(host) }
