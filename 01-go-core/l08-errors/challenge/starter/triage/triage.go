// Package triage decides what on-call should do about an error from a rollout.
package triage

// Class is the action an error calls for. Higher values are more severe.
type Class int

const (
	OK    Class = iota // no error
	Retry              // transient: retry automatically
	Fail               // permanent: fail the job, no human needed
	Page               // needs a human now
)

func (c Class) String() string {
	switch c {
	case OK:
		return "ok"
	case Retry:
		return "retry"
	case Fail:
		return "fail"
	case Page:
		return "page"
	}
	return "unknown"
}

// Classify returns the Class for err. See the challenge README for the rules.
func Classify(err error) Class {
	// TODO
	return Page
}
