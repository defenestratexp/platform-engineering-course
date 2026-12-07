package diskcheck

import "testing"

const gib = 1 << 30

func TestUsedPercent(t *testing.T) {
	if got := UsedPercent(81, 100); got != 81 {
		t.Errorf("UsedPercent(81, 100) = %v, want 81", got)
	}
}

func TestFreeBytes(t *testing.T) {
	if got := FreeBytes(120, 100); got != 0 {
		t.Errorf("FreeBytes(120, 100) = %d, want 0", got)
	}
}

func TestZeroSeverityIsOK(t *testing.T) {
	var s Severity
	if s != OK {
		t.Errorf("zero Severity = %s, want OK", SeverityName(s))
	}
}

func TestFormatBytes(t *testing.T) {
	if got := FormatBytes(20 * gib); got != "20.0 GiB" {
		t.Errorf("FormatBytes(20 GiB) = %q, want %q", got, "20.0 GiB")
	}
}

func TestShortLabel(t *testing.T) {
	if got := ShortLabel("/srv/données", 11); got != "/srv/donné…" {
		t.Errorf("ShortLabel(/srv/données, 11) = %q, want %q", got, "/srv/donné…")
	}
}

func TestSummary(t *testing.T) {
	want := "/var 81% used, 19.0 GiB free [WARNING]"
	if got := Summary("/var", 81*gib, 100*gib); got != want {
		t.Errorf("Summary = %q, want %q", got, want)
	}
}
