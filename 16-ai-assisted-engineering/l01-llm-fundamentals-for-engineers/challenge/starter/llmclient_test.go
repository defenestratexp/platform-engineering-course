package llmclient

import (
	"context"
	"testing"
	"time"

	"example.com/llmclient/internal/fakellm"
)

// A first test to copy from. internal/fakellm is the same fake API verify.sh uses:
// script the replies you want, point the client at srv.URL, then check what came back
// and what the server received (srv.Requests()).
func TestGenerateText(t *testing.T) {
	srv := fakellm.StartSteps(fakellm.Text("hello"))
	defer srv.Close()

	c, err := New(Config{
		BaseURL: srv.URL, Model: "fake-1", MaxAttempts: 3,
		BaseDelay: 10 * time.Millisecond, MaxDelay: 100 * time.Millisecond,
		MaxRetryAfter: 5 * time.Second, AttemptTimeout: 2 * time.Second,
	})
	if err != nil {
		t.Fatal(err)
	}
	rep, err := c.Generate(context.Background(), Request{Messages: []Message{{Role: "user", Content: "hi"}}})
	if err != nil {
		t.Fatal(err)
	}
	if rep.Message.Content != "hello" {
		t.Errorf("content = %q, want hello", rep.Message.Content)
	}
	if n := len(srv.Requests()); n != 1 {
		t.Errorf("server saw %d requests, want 1", n)
	}
}
