package canary

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/url"
	"time"
)

// HTTPSource reads stats from a metrics service: GET {BaseURL}/stats?deployment=NAME
// answers {"requests": N, "errors": M}.
type HTTPSource struct {
	BaseURL string
	Client  *http.Client // nil means a client with a 10-second timeout
}

var defaultClient = &http.Client{Timeout: 10 * time.Second}

// Stats implements Source.
func (h *HTTPSource) Stats(ctx context.Context, deployment string) (Stats, error) {
	client := h.Client
	if client == nil {
		client = defaultClient
	}
	u := h.BaseURL + "/stats?deployment=" + url.QueryEscape(deployment)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return Stats{}, fmt.Errorf("stats %s: %w", deployment, err)
	}
	req.Header.Set("Accept", "application/json")
	resp, err := client.Do(req)
	if err != nil {
		return Stats{}, fmt.Errorf("stats %s: %w", deployment, err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return Stats{}, fmt.Errorf("stats %s: metrics service answered %d", deployment, resp.StatusCode)
	}
	var s Stats
	if err := json.NewDecoder(resp.Body).Decode(&s); err != nil {
		return Stats{}, fmt.Errorf("stats %s: decode: %w", deployment, err)
	}
	return s, nil
}
