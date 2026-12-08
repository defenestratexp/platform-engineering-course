// Package contract verifies a provider against consumer-driven contracts. The file format
// and the matching rules are in ../README.md ("The contract").
//
// The types and Load are provided by the course. Verify is yours. Keep every exported name
// and signature: verify.sh builds against them. Standard library only.
package contract

import (
	"encoding/json"
	"fmt"
	"net/http"
	"os"
)

// Contract is what one consumer expects from one provider.
type Contract struct {
	Consumer     string        `json:"consumer"`
	Provider     string        `json:"provider"`
	Interactions []Interaction `json:"interactions"`
}

// Interaction is one request the consumer makes and the parts of the response it relies on.
type Interaction struct {
	Description   string   `json:"description"`
	ProviderState string   `json:"provider_state,omitempty"`
	Request       Request  `json:"request"`
	Response      Response `json:"response"`
}

// Request is sent to the provider as written.
type Request struct {
	Method  string            `json:"method"`
	Path    string            `json:"path"` // may include a query string
	Headers map[string]string `json:"headers,omitempty"`
	Body    json.RawMessage   `json:"body,omitempty"` // absent: no body
}

// Response is what the consumer relies on.
type Response struct {
	Status   int                `json:"status"`
	Headers  map[string]string  `json:"headers,omitempty"`
	Body     json.RawMessage    `json:"body,omitempty"` // absent: the body isn't checked
	Matchers map[string]Matcher `json:"matchers,omitempty"`
}

// Matcher relaxes the comparison at one path in the body.
type Matcher struct {
	Match string `json:"match"`           // "type" or "regex"
	Regex string `json:"regex,omitempty"` // for "regex"
	Min   int    `json:"min,omitempty"`   // for "type" on an array: at least this many elements
}

// Mismatch is one way the provider broke the contract.
type Mismatch struct {
	Interaction string // the interaction's Description
	Path        string // where: "state", "status", "header.<Name>", "body", "body.a.b[2].c"
	Detail      string // for a human: expected vs actual
}

func (m Mismatch) String() string { return fmt.Sprintf("%s: %s: %s", m.Interaction, m.Path, m.Detail) }

// StateFunc puts the provider into a named state before an interaction runs.
type StateFunc func() error

// Load reads a contract file.
func Load(path string) (Contract, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return Contract{}, err
	}
	var c Contract
	if err := json.Unmarshal(b, &c); err != nil {
		return Contract{}, fmt.Errorf("%s: %w", path, err)
	}
	return c, nil
}

// Verify replays every interaction of c against h and returns every mismatch it finds
// (none means the provider honours the contract). states sets up provider states.
func Verify(c Contract, h http.Handler, states map[string]StateFunc) []Mismatch {
	return []Mismatch{{Path: "status", Detail: "Verify is not implemented"}}
}
