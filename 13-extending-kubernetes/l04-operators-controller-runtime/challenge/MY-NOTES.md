# l04 notes

## The reconcile, step by step
In order, what my Reconcile does, and which steps can return early:

## Ownership
Why a cluster-scoped TenantNamespace can own a Namespace and the objects inside it, and
what would break with a namespaced owner:

What `Owns(...)` does with the delete event when someone deletes `default-deny`:

## The finalizer
Why the registry needs a finalizer when the namespace doesn't:

What happened in verify step 7 (operator stopped, tenant deleted) at each moment, from the
API server's point of view:

How a tenant could get stuck Terminating, and how I'd unstick it:

## Status
How I avoid writing status when nothing changed:

What I saw when I returned an error for `quota.cpu: lots` (log, `kubectl get tns4 -w`):

## CreateOrUpdate or apply
Which one I used for each child, and what a hand-added `spec.hard.secrets` would do under
each:

## Before production
What I'd add: RBAC (which verbs on which resources), leader election, probes, metrics,
tests (unit, envtest, e2e), and what envtest can't test here:

## Edge cases verify.sh found that I missed

## What I'd check first next time
