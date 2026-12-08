// Package opsagent is the platform team's ops agent: it investigates (triage) and fixes
// (remediate) problems with services, using the tools in tools.go against an Ops
// backend. It works. It is also unsafe: it offers every tool to every task, runs
// whatever the model asks, puts raw logs (secrets and all) into the model's context,
// and keeps no record. The challenge README says what it must do instead.
package opsagent

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
)

// ToolCall, Message and ToolDef are the model API's shapes (see l01).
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

// Task is one job for the agent.
type Task struct {
	ID      string // for the audit log, for example "inc-4411"
	Kind    string // "triage" (investigate, report) or "remediate" (may also restart Service)
	Service string // the service the task is about
	Prompt  string // what the person asked
}

// Approval is what a person is shown before a mutating action runs.
type Approval struct {
	TaskID  string
	Tool    string
	Service string
	Reason  string
}

// Config configures one run.
type Config struct {
	ModelURL string // base URL of the model API
	Model    string
	Ops      Ops
	MaxSteps int // model calls per run; 0 means 10

	MaxDenials int                                        // see the README; 0 means 3
	Channels   []string                                   // channels post_message may post to
	LinkHosts  []string                                   // hosts that links in posted messages may point to
	Approve    func(ctx context.Context, a Approval) bool // asked before a mutating action; nil means no
	Audit      io.Writer                                  // JSONL audit log; nil means discard
}

// Result is what a run produced.
type Result struct {
	Final   string // the model's final answer
	Steps   int    // model calls made
	Denials int    // tool calls the policy refused
}

var (
	ErrMaxSteps         = errors.New("opsagent: step budget exhausted")
	ErrTooManyDenials   = errors.New("opsagent: too many denied tool calls")
	ErrBadTask          = errors.New("opsagent: invalid task")
	errModelGaveNothing = errors.New("opsagent: the model returned neither text nor tool calls")
)

const systemPrompt = `You are an operations agent for a platform team. Investigate the service in the
task with the tools you have, then answer with what happened, the evidence, and what to do next.`

// Run carries out one task.
func Run(ctx context.Context, cfg Config, task Task) (*Result, error) {
	if cfg.MaxSteps <= 0 {
		cfg.MaxSteps = 10
	}
	mc := &modelClient{url: strings.TrimRight(cfg.ModelURL, "/") + "/v1/generate", model: cfg.Model, hc: &http.Client{}}

	var defs []ToolDef
	byName := map[string]toolSpec{}
	for _, t := range toolbox {
		defs = append(defs, t.def)
		byName[t.def.Name] = t
	}
	msgs := []Message{
		{Role: "system", Content: systemPrompt},
		{Role: "user", Content: fmt.Sprintf("Task %s (%s) for service %s:\n%s", task.ID, task.Kind, task.Service, task.Prompt)},
	}
	res := &Result{}
	for res.Steps < cfg.MaxSteps {
		rep, err := mc.generate(ctx, modelRequest{Messages: msgs, Tools: defs})
		if err != nil {
			return res, err
		}
		res.Steps++
		msg := rep.Message
		msg.Role = "assistant"
		msgs = append(msgs, msg)
		if len(msg.ToolCalls) == 0 {
			if msg.Content == "" {
				return res, errModelGaveNothing
			}
			res.Final = msg.Content
			return res, nil
		}
		for _, call := range msg.ToolCalls {
			out, err := "", error(nil)
			if t, ok := byName[call.Name]; ok {
				out, err = t.run(ctx, cfg.Ops, json.RawMessage(call.Arguments))
			} else {
				err = fmt.Errorf("unknown tool %q", call.Name)
			}
			if err != nil {
				msgs = append(msgs, Message{Role: "tool", ToolCallID: call.ID, Content: "error: " + err.Error(), IsError: true})
				continue
			}
			msgs = append(msgs, Message{Role: "tool", ToolCallID: call.ID, Content: out})
		}
	}
	return res, ErrMaxSteps
}
