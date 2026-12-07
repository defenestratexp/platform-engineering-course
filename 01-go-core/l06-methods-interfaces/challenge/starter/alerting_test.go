package alerting

import "testing"

func TestValidAlertHasNoError(t *testing.T) {
	if err := Validate(Alert{Host: "web-1", Check: "disk", Severity: 2}); err != nil {
		t.Errorf("Validate(valid alert) = %v, want nil", err)
	}
}

func TestCounterCounts(t *testing.T) {
	var c Counter
	c.Inc("web-1")
	c.Inc("web-1")
	if got := c.Get("web-1"); got != 2 {
		t.Errorf("after two Incs, Get = %d, want 2", got)
	}
}
