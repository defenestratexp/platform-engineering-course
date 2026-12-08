package opsagent

// A minimal model client for the l01 API: one POST per call, a few retries on 429 and
// 5xx. Nothing to change here for this challenge.

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"strings"
	"time"
)

type modelRequest struct {
	Model    string    `json:"model"`
	Messages []Message `json:"messages"`
	Tools    []ToolDef `json:"tools,omitempty"`
}

type modelReply struct {
	Message      Message `json:"message"`
	FinishReason string  `json:"finish_reason"`
}

type modelClient struct {
	url, model string
	hc         *http.Client
}

func (c *modelClient) generate(ctx context.Context, req modelRequest) (*modelReply, error) {
	req.Model = c.model
	body, err := json.Marshal(req)
	if err != nil {
		return nil, err
	}
	for attempt := 1; ; attempt++ {
		hreq, err := http.NewRequestWithContext(ctx, http.MethodPost, c.url, bytes.NewReader(body))
		if err != nil {
			return nil, err
		}
		hreq.Header.Set("Content-Type", "application/json")
		resp, err := c.hc.Do(hreq)
		if err != nil {
			return nil, fmt.Errorf("model call: %w", err)
		}
		b, err := io.ReadAll(io.LimitReader(resp.Body, 8<<20))
		resp.Body.Close()
		if err != nil {
			return nil, fmt.Errorf("model call: %w", err)
		}
		if resp.StatusCode == http.StatusOK {
			var rep modelReply
			if err := json.Unmarshal(b, &rep); err != nil {
				return nil, fmt.Errorf("model call: malformed reply: %w", err)
			}
			return &rep, nil
		}
		retryable := resp.StatusCode == 429 || resp.StatusCode >= 500
		if !retryable || attempt == 3 {
			return nil, fmt.Errorf("model call: HTTP %d: %s", resp.StatusCode, strings.TrimSpace(string(b)))
		}
		wait := time.Duration(attempt) * 200 * time.Millisecond
		if s, err := strconv.Atoi(resp.Header.Get("Retry-After")); err == nil && s >= 0 && s <= 10 {
			wait = time.Duration(s) * time.Second
		}
		select {
		case <-time.After(wait):
		case <-ctx.Done():
			return nil, fmt.Errorf("model call: %w", ctx.Err())
		}
	}
}
