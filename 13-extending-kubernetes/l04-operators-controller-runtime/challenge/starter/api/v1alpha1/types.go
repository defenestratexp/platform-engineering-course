package v1alpha1

import (
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
)

// QuotaSpec is the tenant's resource budget. CPU and Memory are Kubernetes quantities
// ("500m", "2", "4Gi"). The CRD deliberately does not validate them (see the challenge
// README), so the controller must.
type QuotaSpec struct {
	CPU    string `json:"cpu"`
	Memory string `json:"memory"`
	Pods   int32  `json:"pods"`
}

// TenantNamespaceSpec is what a tenant asks for.
type TenantNamespaceSpec struct {
	// Team is the name of the identity-provider group whose members administer the
	// namespace.
	Team  string    `json:"team"`
	Quota QuotaSpec `json:"quota"`
}

// TenantNamespaceStatus is what the controller reports.
type TenantNamespaceStatus struct {
	// ObservedGeneration is the metadata.generation the controller last acted on.
	ObservedGeneration int64 `json:"observedGeneration,omitempty"`
	// Namespace is the name of the namespace the controller manages for this tenant.
	Namespace string `json:"namespace,omitempty"`
	// Conditions follow the Kubernetes API conventions (metav1.Condition).
	Conditions []metav1.Condition `json:"conditions,omitempty"`
}

// TenantNamespace is a cluster-scoped request for a namespace with guard rails.
type TenantNamespace struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   TenantNamespaceSpec   `json:"spec,omitempty"`
	Status TenantNamespaceStatus `json:"status,omitempty"`
}

// TenantNamespaceList is a list of TenantNamespace.
type TenantNamespaceList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`
	Items           []TenantNamespace `json:"items"`
}
