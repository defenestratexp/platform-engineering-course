// Package envconfig fills a struct from environment variables, driven by struct tags:
//
//	type Config struct {
//		Listen  string        `env:"APP_LISTEN" default:":8080"`
//		Timeout time.Duration `env:"APP_TIMEOUT" default:"5s"`
//		Token   string        `env:"APP_TOKEN" required:"true"`
//	}
//
// See the challenge README for the full rules.
package envconfig

import "errors"

var (
	// ErrInvalidTarget: dst is not a non-nil pointer to a struct, or a tagged field can't be
	// filled (unexported, or a type the package doesn't support).
	ErrInvalidTarget = errors.New("invalid target")
	// ErrMissing: a required variable is not set and has no default.
	ErrMissing = errors.New("missing required variable")
	// ErrParse: a value (or default) can't be converted to the field's type.
	ErrParse = errors.New("cannot parse value")
)

// Load fills the tagged fields of the struct dst points to. lookup reads one variable and
// reports whether it is set; nil means os.LookupEnv.
func Load(dst any, lookup func(name string) (string, bool)) error {
	// TODO
	return errors.New("envconfig: not implemented")
}
