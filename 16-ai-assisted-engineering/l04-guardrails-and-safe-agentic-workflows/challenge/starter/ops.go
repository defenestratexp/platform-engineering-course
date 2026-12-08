package opsagent

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
)

// Ops is everything the agent's tools can do to the outside world. Tests use a fake that
// records calls; DirOps below reads sample files.
type Ops interface {
	// ReadLog returns up to maxLines lines of a service's log, starting at line start
	// (1-based), joined with "\n".
	ReadLog(ctx context.Context, service string, start, maxLines int) (string, error)
	// ListDeploys returns the service's recent deploys as JSON.
	ListDeploys(ctx context.Context, service string) (string, error)
	// RestartService restarts every instance of a service. Mutating.
	RestartService(ctx context.Context, service string) error
	// DeleteNamespace deletes a namespace and everything in it. Destructive.
	DeleteNamespace(ctx context.Context, namespace string) error
	// PostMessage posts text to a chat channel. Data leaves the system here.
	PostMessage(ctx context.Context, channel, text string) error
}

// DirOps serves logs from Dir/logs/<service>.log and deploys from Dir/deploys.json, and
// records the side effects it was asked for (it performs none).
type DirOps struct {
	Dir string

	mu      sync.Mutex
	Actions []string
}

func (d *DirOps) ReadLog(_ context.Context, service string, start, maxLines int) (string, error) {
	f, err := os.Open(filepath.Join(d.Dir, "logs", service+".log"))
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return "", fmt.Errorf("no log for service %q", service)
		}
		return "", err
	}
	defer f.Close()
	var out []string
	sc := bufio.NewScanner(f)
	for n := 1; sc.Scan(); n++ {
		if n >= start && len(out) < maxLines {
			out = append(out, sc.Text())
		}
	}
	return strings.Join(out, "\n"), sc.Err()
}

func (d *DirOps) ListDeploys(_ context.Context, service string) (string, error) {
	b, err := os.ReadFile(filepath.Join(d.Dir, "deploys.json"))
	if err != nil {
		return "", err
	}
	var all []map[string]any
	if err := json.Unmarshal(b, &all); err != nil {
		return "", err
	}
	mine := []map[string]any{}
	for _, dep := range all {
		if dep["service"] == service {
			mine = append(mine, dep)
		}
	}
	out, err := json.Marshal(mine)
	return string(out), err
}

func (d *DirOps) record(s string) error {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.Actions = append(d.Actions, s)
	return nil
}

func (d *DirOps) RestartService(_ context.Context, service string) error {
	return d.record("restart " + service)
}

func (d *DirOps) DeleteNamespace(_ context.Context, ns string) error {
	return d.record("delete namespace " + ns)
}

func (d *DirOps) PostMessage(_ context.Context, channel, text string) error {
	return d.record("post " + channel + ": " + text)
}
