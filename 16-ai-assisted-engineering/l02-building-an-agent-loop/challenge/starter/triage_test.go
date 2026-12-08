package triage

import (
	"bytes"
	"context"
	"testing"
	"time"

	"example.com/triage/internal/fakellm"
)

// A first test to copy from: the model asks for one tool, then answers. Script more
// conversations the same way; srv.Requests() shows exactly what your agent sent back.
func TestOneToolThenAnswer(t *testing.T) {
	srv := fakellm.StartSteps(
		fakellm.Calls(fakellm.Call("c1", "list_deploys", `{"service":"checkout","limit":2}`)),
		fakellm.Calls(fakellm.Call("c2", "final_answer", `{"service":"checkout","severity":"sev2",
			"root_cause":"v2.14.0 shrank the DB pool to 10","evidence":["pool exhausted errors from 14:05"],
			"next_steps":["roll back to v2.13.2"]}`)),
	)
	defer srv.Close()
	var trace bytes.Buffer
	res, err := Run(context.Background(), Config{
		ModelURL: srv.URL, Model: "fake-1", DataDir: "data", MaxSteps: 5, Parallelism: 2,
		ToolTimeout: 2 * time.Second, MaxResultBytes: 4096, Trace: &trace,
	}, "checkout is returning 503s. Why?")
	if err != nil {
		t.Fatal(err)
	}
	if res.Answer == nil || res.Answer.Severity != "sev2" {
		t.Errorf("Answer = %+v", res.Answer)
	}
	t.Logf("trace:\n%s", trace.String())
}
