// Package collect has small generic helpers for the slices and sets that inventory and
// reporting tools pass around.
//
// Every function here is a stub. The challenge README has the full contract.
package collect

// Number should allow every integer and floating-point type, including defined types built
// on them (such as `type Millis int64`), and nothing else.
type Number interface {
	int | float64
}

// Sum returns the sum of xs.
func Sum[T Number](xs []T) T {
	var zero T
	return zero
}

// Map returns f applied to each element of xs.
func Map[T, U any](xs []T, f func(T) U) []U {
	return nil
}

// Filter returns the elements of xs for which keep returns true.
func Filter[T any](xs []T, keep func(T) bool) []T {
	return nil
}

// GroupBy groups xs by key.
func GroupBy[T any, K comparable](xs []T, key func(T) K) map[K][]T {
	return nil
}

// MaxOf returns the largest element of xs.
func MaxOf[T any](xs []T) (T, bool) {
	var zero T
	return zero, false
}

// Set is a set of values.
type Set[T any] struct{}

// NewSet returns a set holding items.
func NewSet[T any](items ...T) *Set[T] {
	return &Set[T]{}
}

// Add adds items to the set.
func (s *Set[T]) Add(items ...T) {}

// Has reports whether v is in the set.
func (s *Set[T]) Has(v T) bool { return false }

// Remove removes v from the set.
func (s *Set[T]) Remove(v T) {}

// Len returns the number of elements.
func (s *Set[T]) Len() int { return 0 }

// Union returns a new set with the elements of both sets.
func (s *Set[T]) Union(other *Set[T]) *Set[T] { return &Set[T]{} }

// Sorted returns the set's elements in ascending order.
func Sorted[T any](s *Set[T]) []T { return nil }
