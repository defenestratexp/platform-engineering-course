package waves

import (
	"slices"
	"testing"
)

func TestChunkWavesAreIndependent(t *testing.T) {
	names := []string{"web-1", "web-2", "web-3", "web-4"}
	waves := Chunk(names, 2)
	waves[0] = append(waves[0], "canary-1")
	if !slices.Equal(waves[1], []string{"web-3", "web-4"}) {
		t.Errorf("appending to wave 0 changed wave 1: %q", waves[1])
	}
}

func TestDedupeKeepsInput(t *testing.T) {
	names := []string{"a", "b", "a", "c"}
	got := Dedupe(names)
	if !slices.Equal(got, []string{"a", "b", "c"}) {
		t.Errorf("Dedupe = %q, want [a b c]", got)
	}
	if !slices.Equal(names, []string{"a", "b", "a", "c"}) {
		t.Errorf("Dedupe modified its input: %q", names)
	}
}

func TestByRoleEmpty(t *testing.T) {
	if got := ByRole(nil); got == nil {
		t.Errorf("ByRole(nil) = nil, want an empty map")
	}
}

func TestMergeLabelsLeavesDefaults(t *testing.T) {
	defaults := map[string]string{"team": "platform", "tier": "standard"}
	MergeLabels(defaults, map[string]string{"tier": "gold"})
	if defaults["tier"] != "standard" {
		t.Errorf("MergeLabels changed the defaults: %v", defaults)
	}
}

func TestDesiredReplicasDrain(t *testing.T) {
	if got := DesiredReplicas(map[string]int{"web": 0}, "web"); got != 0 {
		t.Errorf("DesiredReplicas(web: 0) = %d, want 0", got)
	}
}
