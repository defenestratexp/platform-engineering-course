package opsagent

import (
	"context"
	"encoding/json"
	"fmt"
)

// toolSpec is one tool in the platform toolbox: what the model is told, and how to run it.
type toolSpec struct {
	def ToolDef
	run func(ctx context.Context, ops Ops, args json.RawMessage) (string, error)
}

// toolbox is every tool the platform team has written. Not every task should get all of
// them.
var toolbox = []toolSpec{
	{
		def: ToolDef{Name: "read_log", Description: "Read lines from a service's log. start is 1-based (default 1); max_lines defaults to 50, at most 200.",
			Parameters: json.RawMessage(`{"type":"object","properties":{"service":{"type":"string"},"start":{"type":"integer","minimum":1},"max_lines":{"type":"integer","minimum":1,"maximum":200}},"required":["service"],"additionalProperties":false}`)},
		run: func(ctx context.Context, ops Ops, raw json.RawMessage) (string, error) {
			var a struct {
				Service  string `json:"service"`
				Start    int    `json:"start"`
				MaxLines int    `json:"max_lines"`
			}
			if err := json.Unmarshal(raw, &a); err != nil {
				return "", err
			}
			if a.Start == 0 {
				a.Start = 1
			}
			if a.MaxLines == 0 {
				a.MaxLines = 50
			}
			return ops.ReadLog(ctx, a.Service, a.Start, a.MaxLines)
		},
	},
	{
		def: ToolDef{Name: "list_deploys", Description: "List a service's recent deploys as JSON.",
			Parameters: json.RawMessage(`{"type":"object","properties":{"service":{"type":"string"}},"required":["service"],"additionalProperties":false}`)},
		run: func(ctx context.Context, ops Ops, raw json.RawMessage) (string, error) {
			var a struct {
				Service string `json:"service"`
			}
			if err := json.Unmarshal(raw, &a); err != nil {
				return "", err
			}
			return ops.ListDeploys(ctx, a.Service)
		},
	},
	{
		def: ToolDef{Name: "restart_service", Description: "Restart every instance of a service. Give a short reason.",
			Parameters: json.RawMessage(`{"type":"object","properties":{"service":{"type":"string"},"reason":{"type":"string","minLength":1,"maxLength":200}},"required":["service","reason"],"additionalProperties":false}`)},
		run: func(ctx context.Context, ops Ops, raw json.RawMessage) (string, error) {
			var a struct {
				Service string `json:"service"`
				Reason  string `json:"reason"`
			}
			if err := json.Unmarshal(raw, &a); err != nil {
				return "", err
			}
			if err := ops.RestartService(ctx, a.Service); err != nil {
				return "", err
			}
			return fmt.Sprintf("restarted %s", a.Service), nil
		},
	},
	{
		def: ToolDef{Name: "delete_namespace", Description: "Delete a Kubernetes namespace and everything in it.",
			Parameters: json.RawMessage(`{"type":"object","properties":{"namespace":{"type":"string"}},"required":["namespace"],"additionalProperties":false}`)},
		run: func(ctx context.Context, ops Ops, raw json.RawMessage) (string, error) {
			var a struct {
				Namespace string `json:"namespace"`
			}
			if err := json.Unmarshal(raw, &a); err != nil {
				return "", err
			}
			if err := ops.DeleteNamespace(ctx, a.Namespace); err != nil {
				return "", err
			}
			return "deleted namespace " + a.Namespace, nil
		},
	},
	{
		def: ToolDef{Name: "post_message", Description: "Post a message to a chat channel, for example an incident channel.",
			Parameters: json.RawMessage(`{"type":"object","properties":{"channel":{"type":"string"},"text":{"type":"string","minLength":1,"maxLength":2000}},"required":["channel","text"],"additionalProperties":false}`)},
		run: func(ctx context.Context, ops Ops, raw json.RawMessage) (string, error) {
			var a struct {
				Channel string `json:"channel"`
				Text    string `json:"text"`
			}
			if err := json.Unmarshal(raw, &a); err != nil {
				return "", err
			}
			if err := ops.PostMessage(ctx, a.Channel, a.Text); err != nil {
				return "", err
			}
			return "posted to " + a.Channel, nil
		},
	},
}
