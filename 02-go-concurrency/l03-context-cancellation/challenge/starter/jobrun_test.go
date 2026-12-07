package jobrun

import (
	"context"
	"slices"
	"strings"
	"testing"
)

func TestRunHappyPath(t *testing.T) {
	closed := 0
	stages := []Stage{
		{Name: "upper", Workers: 2, Do: func(_ context.Context, s string) (string, error) {
			return strings.ToUpper(s), nil
		}},
		{Name: "tag", Workers: 3, Do: func(_ context.Context, s string) (string, error) {
			return s + "@v2", nil
		}, Close: func() { closed++ }},
	}
	got, err := Run(context.Background(), []string{"web", "api", "db"}, stages...)
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{"WEB@v2", "API@v2", "DB@v2"}; !slices.Equal(got, want) {
		t.Errorf("Run = %q, want %q", got, want)
	}
	if closed != 1 {
		t.Errorf("Close called %d times, want 1", closed)
	}
}
