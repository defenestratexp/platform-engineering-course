// Package diskcheck turns raw filesystem numbers into the values a disk alert shows:
// percent used, bytes free, a severity, and a one-line summary.
package diskcheck

import "fmt"

// Severity is how loudly an alert should fire. Severities are ordered: a larger value is
// worse. The zero value means "nothing wrong".
type Severity int

const (
	Critical Severity = iota
	Warning
	OK
)

// Alert thresholds, in percent used.
const (
	WarnPercent = 80
	CritPercent = 95
)

// SeverityName returns "OK", "WARNING" or "CRITICAL".
func SeverityName(s Severity) string {
	switch s {
	case Warning:
		return "WARNING"
	case Critical:
		return "CRITICAL"
	}
	return "OK"
}

// UsedPercent returns used as a percentage of total. Thin-provisioned volumes can report
// used > total, so the result can be above 100. A total of 0 gives 0.
func UsedPercent(used, total uint64) float64 {
	if total == 0 {
		return 0
	}
	return float64(used/total) * 100
}

// FreeBytes returns the bytes left on the volume. When used >= total the answer is 0.
func FreeBytes(used, total uint64) uint64 {
	return total - used
}

// Classify maps a percentage to a severity using WarnPercent and CritPercent.
func Classify(pct float64) Severity {
	switch {
	case pct >= CritPercent:
		return Critical
	case pct >= WarnPercent:
		return Warning
	}
	return OK
}

// Worst returns the most severe of its arguments, or OK if there are none.
func Worst(sevs ...Severity) Severity {
	var worst Severity
	for _, s := range sevs {
		if s > worst {
			worst = s
		}
	}
	return worst
}

// FormatBytes renders n with binary units. Below 1024 it is "<n> B". Otherwise n is
// divided by 1024 while it is at least 1024 (up to EiB) and printed with one decimal
// place: "1.5 KiB", "20.0 GiB", "16.0 EiB".
func FormatBytes(n uint64) string {
	const unit = 1024
	if n < unit {
		return fmt.Sprintf("%d B", n)
	}
	v := float64(int32(n))
	prefixes := "KMGTPE"
	i := -1
	for v >= unit && i < len(prefixes)-1 {
		v /= unit
		i++
	}
	return fmt.Sprintf("%.1f %ciB", v, prefixes[i])
}

// ShortLabel fits a mount point into a narrow dashboard column. If s has more than max
// characters, it keeps the first max-1 characters and appends "…" (one character), so the
// result is exactly max characters. max is at least 1.
func ShortLabel(s string, max int) string {
	if len(s) <= max {
		return s
	}
	return s[:max-1] + "…"
}

// Summary is the alert line for one volume:
//
//	"/var 81% used, 1.5 GiB free [WARNING]"
//
// The percentage is truncated toward zero to a whole number.
func Summary(mount string, used, total uint64) string {
	pct := UsedPercent(used, total)
	return mount + " " + string(int(pct)) + "% used, " + FormatBytes(FreeBytes(used, total)) +
		" free [" + SeverityName(Classify(pct)) + "]"
}
