package main

import (
	"context"

	"k8s.io/client-go/rest"
)

// bump adds exactly 1 to the integer stored under data[key] of ConfigMap ns/name (a
// missing key counts as 0) and returns nil once the new value is stored.
//
// Many copies run at the same time against the same ConfigMap. N successful calls must
// add exactly N. A write conflict with another copy is not a failure: deal with it.
// Return an error only for a real failure (the ConfigMap does not exist, the value is
// not an integer, the cluster is unreachable).
//
// Use the typed clientset (k8s.io/client-go/kubernetes).
func bump(ctx context.Context, cfg *rest.Config, ns, name, key string) error {
	return errNotImplemented
}
