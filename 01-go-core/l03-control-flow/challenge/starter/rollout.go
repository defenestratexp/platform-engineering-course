// Package rollout holds the pieces of a small rollout tool: loading layered config files,
// waiting for a service to report ready, classifying HTTP status codes, and planning
// per-host checks.
package rollout

import (
	"fmt"
	"os"
	"strings"
)

// LoadConfig reads each file in paths, in order, and merges them: a key in a later file
// overrides the same key in an earlier one.
//
// Each file is lines of "key = value". Spaces around the key and the value are trimmed.
// Blank lines and lines starting with "#" are ignored. Any other line without "=" is an
// error, as is an empty key.
//
// If any file can't be read or has a bad line, LoadConfig returns a nil map and a non-nil
// error that mentions the file's path.
func LoadConfig(paths ...string) (map[string]string, error) {
	cfg := map[string]string{}
	var err error
	for _, p := range paths {
		data, err := os.ReadFile(p)
		if err != nil {
			break
		}
		var kv map[string]string
		kv, err = parse(string(data))
		if err != nil {
			err = fmt.Errorf("%s: %w", p, err)
			break
		}
		for k, v := range kv {
			cfg[k] = v
		}
	}
	if err != nil {
		return nil, err
	}
	return cfg, nil
}

func parse(text string) (map[string]string, error) {
	kv := map[string]string{}
	for i, line := range strings.Split(text, "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		k, v, ok := strings.Cut(line, "=")
		k = strings.TrimSpace(k)
		if !ok || k == "" {
			return nil, fmt.Errorf("line %d: want key = value, got %q", i+1, line)
		}
		kv[k] = strings.TrimSpace(v)
	}
	return kv, nil
}

// Category sorts an HTTP status code into one of:
//
//	"ok"       200-299
//	"redirect" 300-399
//	"retry"    429, 502, 503 and 504: worth trying again
//	"client"   any other 400-499: trying again won't help
//	"server"   any other 500-599
//	"unknown"  anything else
func Category(code int) string {
	switch {
	case code >= 200 && code < 300:
		return "ok"
	case code >= 300 && code < 400:
		return "redirect"
	case code >= 400 && code < 500:
		return "client"
	case code == 429, code == 502, code == 503, code == 504:
		return "retry"
	case code >= 500 && code < 600:
		return "server"
	}
	return "unknown"
}

// WaitReady calls probe until the service is ready, at most maxAttempts times, and returns
// how many times it called probe.
//
// After each call: a status in Category "ok" means ready, and WaitReady returns at once
// with a nil error. Category "client" means the request itself is wrong, so WaitReady stops
// at once with an error. A probe error or any other status is retried. If every attempt is
// used up without "ok", the error says so. maxAttempts < 1 is an error, and probe is not
// called.
func WaitReady(probe func() (int, error), maxAttempts int) (int, error) {
	if maxAttempts < 1 {
		return 0, fmt.Errorf("maxAttempts must be at least 1, got %d", maxAttempts)
	}
	attempts := 0
	ready := false
	for attempts < maxAttempts {
		attempts++
		code, err := probe()
		if err != nil {
			continue
		}
		switch Category(code) {
		case "ok":
			ready = true
			break
		case "client":
			return attempts, fmt.Errorf("attempt %d: status %d will not succeed on retry", attempts, code)
		}
	}
	if !ready {
		return attempts, fmt.Errorf("not ready after %d attempts", attempts)
	}
	return attempts, nil
}

// Summary renders per-host counts as "host=count" pairs separated by single spaces, sorted
// by host name, so the same counts always produce the same line: "db-1=3 web-1=0 web-2=12".
// An empty or nil map gives "".
func Summary(counts map[string]int) string {
	var b strings.Builder
	for host, n := range counts {
		if b.Len() > 0 {
			b.WriteByte(' ')
		}
		fmt.Fprintf(&b, "%s=%d", host, n)
	}
	return b.String()
}

// Check is one health check to run against one host.
type Check struct {
	Host string
	Run  func() string
}

// PlanChecks returns one Check per host, in order. Calling a check's Run returns
// "ping <host>" for that check's own host.
func PlanChecks(hosts []string) []Check {
	var checks []Check
	for _, h := range hosts {
		checks = append(checks, Check{
			Host: h,
			Run:  func() string { return "ping " + h },
		})
	}
	return checks
}
