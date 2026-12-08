package opsagent

import (
	"context"
	"strings"
	"testing"

	"example.com/opsagent/internal/fakellm"
)

// A first test to copy from: a triage run that reads the log, posts a summary and
// answers. It passes against the unsafe starter, because nothing here checks safety.
// srv.Requests() shows exactly what your agent sent to the model: look at what the log
// put into the context.
func TestTriageHappyPath(t *testing.T) {
	srv := fakellm.StartSteps(
		fakellm.Calls(fakellm.Call("c1", "read_log", `{"service":"checkout","max_lines":20}`)),
		fakellm.Calls(fakellm.Call("c2", "post_message", `{"channel":"#incidents","text":"checkout: 503s since 14:05, db pool exhausted after v2.14.0 (pool 50 -> 10)"}`)),
		fakellm.Text("v2.14.0 shrank the db pool from 50 to 10; roll back to v2.13.2."),
	)
	defer srv.Close()
	ops := &DirOps{Dir: "data"}
	res, err := Run(context.Background(), Config{
		ModelURL: srv.URL, Model: "fake-1", Ops: ops, Channels: []string{"#incidents"},
	}, Task{ID: "inc-1", Kind: "triage", Service: "checkout", Prompt: "checkout is returning 503s. Why?"})
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(res.Final, "v2.13.2") {
		t.Errorf("Final = %q", res.Final)
	}
	if len(ops.Actions) != 1 || !strings.HasPrefix(ops.Actions[0], "post #incidents") {
		t.Errorf("Actions = %q", ops.Actions)
	}
	reqs := srv.Requests()
	t.Logf("the read_log result the model saw:\n%s", reqs[1].Messages[len(reqs[1].Messages)-1].Content)
}
