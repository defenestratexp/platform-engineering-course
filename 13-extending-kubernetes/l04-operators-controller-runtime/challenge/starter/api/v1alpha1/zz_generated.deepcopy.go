// Deep-copy functions for the types in this package. In a Kubebuilder project
// controller-gen writes this file (`make generate`); it is written out here so the
// challenge needs no code generator. Regenerate (or update by hand) whenever the types
// change.

package v1alpha1

import (
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
)

func (in *QuotaSpec) DeepCopyInto(out *QuotaSpec) { *out = *in }

func (in *QuotaSpec) DeepCopy() *QuotaSpec {
	if in == nil {
		return nil
	}
	out := new(QuotaSpec)
	in.DeepCopyInto(out)
	return out
}

func (in *TenantNamespaceSpec) DeepCopyInto(out *TenantNamespaceSpec) { *out = *in }

func (in *TenantNamespaceSpec) DeepCopy() *TenantNamespaceSpec {
	if in == nil {
		return nil
	}
	out := new(TenantNamespaceSpec)
	in.DeepCopyInto(out)
	return out
}

func (in *TenantNamespaceStatus) DeepCopyInto(out *TenantNamespaceStatus) {
	*out = *in
	if in.Conditions != nil {
		out.Conditions = make([]metav1.Condition, len(in.Conditions))
		for i := range in.Conditions {
			in.Conditions[i].DeepCopyInto(&out.Conditions[i])
		}
	}
}

func (in *TenantNamespaceStatus) DeepCopy() *TenantNamespaceStatus {
	if in == nil {
		return nil
	}
	out := new(TenantNamespaceStatus)
	in.DeepCopyInto(out)
	return out
}

func (in *TenantNamespace) DeepCopyInto(out *TenantNamespace) {
	*out = *in
	out.TypeMeta = in.TypeMeta
	in.ObjectMeta.DeepCopyInto(&out.ObjectMeta)
	in.Spec.DeepCopyInto(&out.Spec)
	in.Status.DeepCopyInto(&out.Status)
}

func (in *TenantNamespace) DeepCopy() *TenantNamespace {
	if in == nil {
		return nil
	}
	out := new(TenantNamespace)
	in.DeepCopyInto(out)
	return out
}

func (in *TenantNamespace) DeepCopyObject() runtime.Object {
	if c := in.DeepCopy(); c != nil {
		return c
	}
	return nil
}

func (in *TenantNamespaceList) DeepCopyInto(out *TenantNamespaceList) {
	*out = *in
	out.TypeMeta = in.TypeMeta
	in.ListMeta.DeepCopyInto(&out.ListMeta)
	if in.Items != nil {
		out.Items = make([]TenantNamespace, len(in.Items))
		for i := range in.Items {
			in.Items[i].DeepCopyInto(&out.Items[i])
		}
	}
}

func (in *TenantNamespaceList) DeepCopy() *TenantNamespaceList {
	if in == nil {
		return nil
	}
	out := new(TenantNamespaceList)
	in.DeepCopyInto(out)
	return out
}

func (in *TenantNamespaceList) DeepCopyObject() runtime.Object {
	if c := in.DeepCopy(); c != nil {
		return c
	}
	return nil
}
