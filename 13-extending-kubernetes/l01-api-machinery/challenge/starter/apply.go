package main

import (
	"context"

	"k8s.io/client-go/rest"
)

// apply server-side applies every object in the YAML file at path (one or more documents
// separated by ---) as field manager `manager`. Namespaced objects go into ns, whatever
// the file says; cluster-scoped objects are refused (return an error) because this tool
// is only for namespaced config.
//
// The file can hold any kind the server knows, built-in or custom, so you cannot use a
// typed client: decode into unstructured objects, map each object's GroupVersionKind to
// the resource that serves it (discovery and a RESTMapper), and apply with the dynamic
// client.
//
// The contract (graded):
//   - fields owned by other managers that the file does not mention are left alone;
//   - a field this manager applied before and the file no longer contains is removed
//     (unless another manager also owns it);
//   - if another manager owns a field the file sets to a different value and force is
//     false, return an error that wraps ErrConflict and names the other manager (the
//     server's conflict message does); nothing is changed;
//   - with force true, take ownership of those fields.
func apply(ctx context.Context, cfg *rest.Config, ns, path, manager string, force bool) error {
	return errNotImplemented
}
