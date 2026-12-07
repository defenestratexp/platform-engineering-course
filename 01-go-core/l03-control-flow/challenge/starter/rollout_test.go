package rollout

import "testing"

func TestLoadConfigMissingFile(t *testing.T) {
	cfg, err := LoadConfig("testdata/base.conf", "testdata/does-not-exist.conf")
	if err == nil {
		t.Fatalf("LoadConfig with a missing file returned no error (cfg = %v)", cfg)
	}
}

func TestLoadConfigBrokenFile(t *testing.T) {
	if _, err := LoadConfig("testdata/broken.conf"); err == nil {
		t.Fatalf("LoadConfig with a bad line returned no error")
	}
}

func TestWaitReadyStopsWhenReady(t *testing.T) {
	codes := []int{503, 503, 200}
	calls := 0
	probe := func() (int, error) {
		c := codes[min(calls, len(codes)-1)]
		calls++
		return c, nil
	}
	n, err := WaitReady(probe, 10)
	if err != nil || n != 3 {
		t.Errorf("WaitReady = (%d, %v), want (3, nil)", n, err)
	}
}

func TestPlanChecks(t *testing.T) {
	checks := PlanChecks([]string{"web-1", "web-2"})
	if got := checks[0].Run(); got != "ping web-1" {
		t.Errorf("checks[0].Run() = %q, want %q", got, "ping web-1")
	}
}
