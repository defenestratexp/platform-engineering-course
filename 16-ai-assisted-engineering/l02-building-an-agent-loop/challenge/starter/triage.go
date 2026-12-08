// Package triage is an ops triage agent: it gives a model four tools over a directory of
// logs, metrics and deploys, runs the tools the model asks for, and returns a structured
// diagnosis. The contract is in the challenge README.
//
// Keep every exported name and signature in this file exactly as declared: verify.sh
// tests the package through them. Replace the bodies, add unexported code and more
// files, and write your own tests. internal/fakellm is the fake model API; you may copy
// your l01 client into this module (as an internal package or plain files) and use it.
package triage

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"time"
)

// ToolCall, Message and ToolDef are the model API's wire types (as in l01).
type ToolCall struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	Arguments string `json:"arguments"`
}

type Message struct {
	Role       string     `json:"role"`
	Content    string     `json:"content,omitempty"`
	ToolCalls  []ToolCall `json:"tool_calls,omitempty"`
	ToolCallID string     `json:"tool_call_id,omitempty"`
	IsError    bool       `json:"is_error,omitempty"`
}

type ToolDef struct {
	Name        string          `json:"name"`
	Description string          `json:"description,omitempty"`
	Parameters  json.RawMessage `json:"parameters,omitempty"`
}

// Tool is one tool the agent can offer the model. Parameters is a JSON Schema (the
// subset from l01). Run gets the arguments after they passed validation. A ReadOnly
// tool has no side effects and may run concurrently with other ReadOnly tools.
type Tool struct {
	Name        string
	Description string
	Parameters  json.RawMessage
	ReadOnly    bool
	Run         func(ctx context.Context, args json.RawMessage) (string, error)
}

// Proposal is a rollback the model proposes. A human (Config.Approve) decides.
type Proposal struct {
	Service   string `json:"service"`
	ToVersion string `json:"to_version"`
	Reason    string `json:"reason"`
}

// Answer is the agent's final, structured diagnosis (the final_answer tool's arguments).
type Answer struct {
	Service   string   `json:"service"`
	Severity  string   `json:"severity"`
	RootCause string   `json:"root_cause"`
	Evidence  []string `json:"evidence"`
	NextSteps []string `json:"next_steps"`
}

// Config configures one run. See the README for each field.
type Config struct {
	ModelURL       string
	Model          string
	DataDir        string
	MaxSteps       int
	Parallelism    int
	ToolTimeout    time.Duration
	MaxResultBytes int
	Allowed        []string
	Approve        func(ctx context.Context, p Proposal) bool
	ExtraTools     []Tool
	Trace          io.Writer
}

// Result is what a run produced, returned even when Run also returns an error.
type Result struct {
	Answer    *Answer
	Steps     int
	Proposals []Proposal
	Messages  []Message
}

var (
	// ErrMaxSteps: the run used Config.MaxSteps model turns without a final answer.
	ErrMaxSteps = errors.New("triage: step budget exhausted")
	// ErrNoAnswer: the model answered in prose again after being asked to use final_answer.
	ErrNoAnswer = errors.New("triage: the model did not submit a final answer")
)

// Run triages task. It always returns a non-nil *Result.
func Run(ctx context.Context, cfg Config, task string) (*Result, error) {
	return &Result{}, errors.New("not implemented")
}
