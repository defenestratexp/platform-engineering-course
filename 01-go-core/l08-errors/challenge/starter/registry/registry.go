// Package registry resolves image tags to content digests on an OCI-style registry.
package registry

import (
	"context"
	"errors"
	"fmt"
	"net/http"
)

// ErrNotFound means the registry answered that the image or the tag does not exist.
var ErrNotFound = errors.New("image or tag not found")

// HTTPError is returned when the registry answers with a status code the client does not
// handle itself.
type HTTPError struct {
	Method     string
	URL        string
	StatusCode int
}

func (e *HTTPError) Error() string {
	return fmt.Sprintf("%s %s: %d %s", e.Method, e.URL, e.StatusCode, http.StatusText(e.StatusCode))
}

// Doer sends one HTTP request. *http.Client satisfies it; tests use a fake.
type Doer interface {
	Do(req *http.Request) (*http.Response, error)
}

// Client talks to one registry.
type Client struct {
	BaseURL string // for example https://registry.example.com
	HTTP    Doer
}

// Resolve returns the digest that image:tag currently points at.
func (c *Client) Resolve(ctx context.Context, image, tag string) (string, error) {
	url := c.BaseURL + "/v2/" + image + "/manifests/" + tag
	req, err := http.NewRequestWithContext(ctx, http.MethodHead, url, nil)
	if err != nil {
		return "", fmt.Errorf("resolve %s:%s: %w", image, tag, err)
	}
	resp, err := c.HTTP.Do(req)
	if err != nil {
		return "", fmt.Errorf("resolve %s:%s: %w", image, tag, err)
	}
	defer resp.Body.Close()

	switch resp.StatusCode {
	case http.StatusOK:
	case http.StatusNotFound:
		return "", fmt.Errorf("resolve %s:%s: %v", image, tag, ErrNotFound)
	default:
		return "", &HTTPError{Method: req.Method, URL: url, StatusCode: resp.StatusCode}
	}

	digest := resp.Header.Get("Docker-Content-Digest")
	if digest == "" {
		return "", fmt.Errorf("resolve %s:%s: registry sent no Docker-Content-Digest header", image, tag)
	}
	return digest, nil
}
