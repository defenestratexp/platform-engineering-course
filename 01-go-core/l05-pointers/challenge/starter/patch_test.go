package patch

import "testing"

func TestEmptyPatchChangesNothing(t *testing.T) {
	d := Deployment{Image: "web:1.4", Replicas: 3}
	p, err := Decode([]byte(`{}`))
	if err != nil {
		t.Fatalf("Decode({}) error: %v", err)
	}
	if got := Apply(d, p); got.Replicas != 3 || got.Image != "web:1.4" {
		t.Errorf("Apply(d, {}) = %+v, want it unchanged", got)
	}
}

func TestExplicitZeroReplicas(t *testing.T) {
	d := Deployment{Image: "web:1.4", Replicas: 3}
	p, err := Decode([]byte(`{"replicas": 0}`))
	if err != nil {
		t.Fatalf("Decode error: %v", err)
	}
	if got := Apply(d, p); got.Replicas != 0 {
		t.Errorf("Apply(d, {replicas: 0}).Replicas = %d, want 0", got.Replicas)
	}
}
