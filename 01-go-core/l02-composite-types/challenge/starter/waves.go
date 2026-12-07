// Package waves plans rolling deploys: it splits an inventory of hosts into waves, groups
// hosts by role, and works out each host's labels and replica counts.
package waves

// Host is one machine in the inventory.
type Host struct {
	Name   string
	Role   string
	Labels map[string]string
}

// DefaultReplicas is used for a role that has no entry in the replica config.
const DefaultReplicas = 2

// Chunk splits names into consecutive waves of at most size names each; the last wave may
// be shorter. size < 1 returns nil.
//
// The waves are independent values: appending to or changing one wave never changes another
// wave or names, and changing names afterwards never changes the waves.
func Chunk(names []string, size int) [][]string {
	if size < 1 {
		return nil
	}
	var waves [][]string
	for len(names) > size {
		waves = append(waves, names[:size])
		names = names[size:]
	}
	if len(names) > 0 {
		waves = append(waves, names)
	}
	return waves
}

// Dedupe returns names with duplicates removed, keeping the first occurrence of each name
// in its original order. It never modifies names. The result is never nil: an empty or nil
// input gives an empty, non-nil slice, so it encodes to JSON as [] rather than null.
func Dedupe(names []string) []string {
	seen := map[string]bool{}
	out := names[:0]
	for _, n := range names {
		if seen[n] {
			continue
		}
		seen[n] = true
		out = append(out, n)
	}
	return out
}

// ByRole groups host names by role, each group in inventory order. Hosts with an empty
// Role go under "unassigned". The result is never nil.
func ByRole(hosts []Host) map[string][]string {
	var groups map[string][]string
	for _, h := range hosts {
		role := h.Role
		if role == "" {
			role = "unassigned"
		}
		groups[role] = append(groups[role], h.Name)
	}
	return groups
}

// MergeLabels returns a host's effective labels: the defaults, overridden by the host's own
// labels. A host label whose value is "" removes that key from the result. Neither input map
// is modified, and the result is never nil. Either input may be nil.
func MergeLabels(defaults, host map[string]string) map[string]string {
	merged := defaults
	for k, v := range host {
		if v == "" {
			delete(merged, k)
			continue
		}
		merged[k] = v
	}
	return merged
}

// DesiredReplicas returns the replica count configured for role. A role that is present
// in cfg uses its value, even 0 (that is how a role is drained). A role that is missing,
// or a nil cfg, uses DefaultReplicas.
func DesiredReplicas(cfg map[string]int, role string) int {
	if n := cfg[role]; n != 0 {
		return n
	}
	return DefaultReplicas
}
