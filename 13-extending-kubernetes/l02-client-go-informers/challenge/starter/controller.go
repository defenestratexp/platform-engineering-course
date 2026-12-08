package main

import (
	"context"
	"errors"

	"k8s.io/client-go/kubernetes"
)

const (
	// TrackLabel marks a Deployment for the inventory: value "true".
	TrackLabel = "inventory.course.example.dev/track"
	// InventoryName is the ConfigMap the controller owns, in the same namespace.
	InventoryName = "inventory"
	// ManagedByLabel and ManagedByValue go on the inventory ConfigMap.
	ManagedByLabel = "app.kubernetes.io/managed-by"
	ManagedByValue = "inventory-controller"
)

// run is the controller. It returns when ctx is cancelled (return nil or ctx.Err()), or
// with an error if it cannot start (for example, the caches never sync).
//
// Desired state, recomputed from scratch every time:
//   - ConfigMap InventoryName exists in ns, labelled ManagedByLabel=ManagedByValue.
//   - Its data has exactly one key per Deployment in ns labelled TrackLabel=true, and no
//     other keys. Key: the Deployment's name. Value: spec.replicas (1 if unset), one
//     space, then the container images in container order joined with commas:
//     "3 registry.example.com/web:1.4,registry.example.com/log-agent:2.0".
//   - No tracked Deployments: the ConfigMap still exists, with no data.
//
// How (graded from the outside, by behaviour):
//   - informers (one shared factory) and listers for reads, a rate-limited workqueue
//     between the event handlers and the worker, a worker that reconciles the whole
//     desired state;
//   - changes to Deployments, to the label, and to the ConfigMap itself (edited or
//     deleted by someone else) are repaired within seconds;
//   - after a restart it converges, including on deletes it never saw an event for;
//   - when nothing changes, it sends no writes, and no list requests beyond its
//     informers' own.
func run(ctx context.Context, cs kubernetes.Interface, ns string) error {
	return errors.New("not implemented yet")
}
