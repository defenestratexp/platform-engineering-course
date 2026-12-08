package main

import (
	"context"
	"io"

	"k8s.io/client-go/rest"
)

// watchCmd watches ConfigMaps in ns that match selector, starting strictly after
// resourceVersion since, and writes one line to out per change event:
//
//	ADDED cfg-a 1
//	MODIFIED cfg-a 2
//	DELETED cfg-a 2
//
// that is, the event type, the object's name, and the object's data["v"] (or "-" if the
// key is absent). Nothing else goes to out; diagnostics go to stderr. It returns nil after
// writing count lines.
//
// The connection to the API server can drop at any time (the grader kills the proxy it
// connects through, makes changes, and brings the proxy back). After a drop, carry on
// from exactly where you were: no event missed, none printed twice, and no relist (a
// relist would print the current objects again as ADDED). Keep retrying, with a short
// backoff, until ctx is cancelled.
//
// If the server says the requested resourceVersion is too old to serve (HTTP 410 Gone,
// either as the response to the watch request or as an ERROR event in the stream), print
// nothing to out and return an error that wraps ErrExpired.
func watchCmd(ctx context.Context, cfg *rest.Config, ns, selector, since string, count int, out io.Writer) error {
	return errNotImplemented
}
