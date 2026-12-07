package collect

import (
	"slices"
	"testing"
)

type millis int64

func TestSumDefinedType(t *testing.T) {
	if got := Sum([]millis{250, 750, 1000}); got != 2000 {
		t.Errorf("Sum(millis) = %d, want 2000", got)
	}
}

func TestSetBasics(t *testing.T) {
	s := NewSet("web-1", "web-2", "web-1")
	if s.Len() != 2 || !s.Has("web-2") || s.Has("db-1") {
		t.Errorf("NewSet(web-1, web-2, web-1): Len %d, Has(web-2) %v, Has(db-1) %v", s.Len(), s.Has("web-2"), s.Has("db-1"))
	}
	if got := Sorted(NewSet(3, 1, 2)); !slices.Equal(got, []int{1, 2, 3}) {
		t.Errorf("Sorted = %v, want [1 2 3]", got)
	}
}
