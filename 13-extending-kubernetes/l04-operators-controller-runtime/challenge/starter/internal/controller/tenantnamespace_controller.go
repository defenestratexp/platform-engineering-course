// Package controller holds the TenantNamespace reconciler. The contract is in
// ../../../README.md; the short version is on Reconcile.
package controller

import (
	"context"

	"k8s.io/apimachinery/pkg/runtime"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/log"

	tenancyv1alpha1 "example.com/tenant-operator/api/v1alpha1"
)

const (
	// Finalizer is the finalizer the controller puts on every TenantNamespace.
	Finalizer = "l04.course.example.dev/registry-cleanup"
	// RegistryName is the shared ConfigMap, in RegistryNamespace, listing every tenant.
	RegistryName = "tenant-registry"
	// TenantLabel goes on the tenant's Namespace, value: the TenantNamespace's name.
	TenantLabel = "tenant.course.example.dev/name"
	// CourseLabel goes on the tenant's Namespace too: course=platform-engineering.
	CourseLabel = "course"

	QuotaName         = "tenant-quota"
	NetworkPolicyName = "default-deny"
	RoleBindingName   = "tenant-admins"

	ConditionReady = "Ready"
)

// TenantNamespaceReconciler reconciles TenantNamespace objects.
type TenantNamespaceReconciler struct {
	client.Client
	Scheme            *runtime.Scheme
	RegistryNamespace string
}

// Reconcile makes the world match one TenantNamespace (cluster-scoped; req.Name is its
// name, req.Namespace is empty). For a TenantNamespace X that is not being deleted:
//
//   - X carries Finalizer.
//   - Namespace X exists, labelled TenantLabel=X and CourseLabel=platform-engineering,
//     controlled by X (owner reference with controller=true).
//   - In it, all controlled by X: ResourceQuota QuotaName with hard requests.cpu,
//     requests.memory and pods from spec.quota; NetworkPolicy NetworkPolicyName selecting
//     every pod, policy types Ingress and Egress, no rules (deny all); RoleBinding
//     RoleBindingName binding ClusterRole "edit" to the group spec.team.
//   - ConfigMap RegistryName in r.RegistryNamespace has data[X] = spec.team.
//   - status.namespace = X, status.observedGeneration = metadata.generation, and
//     condition Ready=True, reason Reconciled, observedGeneration = metadata.generation.
//   - If spec.quota.cpu or .memory is not a valid quantity: condition Ready=False, reason
//     InvalidSpec, a message naming the field; observedGeneration still updated; nothing
//     else changed; and no retry loop (a retry cannot fix a bad spec; the next spec
//     change will trigger a reconcile).
//
// When X is being deleted: remove data[X] from the registry, then remove Finalizer. The
// Namespace and everything in it go through garbage collection (owner references).
//
// Anything that drifts (deleted or edited by hand) is put back. Writes happen only when
// something differs.
func (r *TenantNamespaceReconciler) Reconcile(ctx context.Context, req ctrl.Request) (ctrl.Result, error) {
	logger := log.FromContext(ctx)
	logger.Info("reconcile: not implemented yet")
	return ctrl.Result{}, nil
}

// SetupWithManager registers the controller: what it reconciles (For) and which other
// objects' events should trigger a reconcile of their owner.
func (r *TenantNamespaceReconciler) SetupWithManager(mgr ctrl.Manager) error {
	return ctrl.NewControllerManagedBy(mgr).
		For(&tenancyv1alpha1.TenantNamespace{}).
		Named("tenantnamespace").
		Complete(r)
}
