// Command showconfig loads its configuration from the environment and prints it, with the
// token masked.
package main

import (
	"fmt"
	"os"
	"strings"
	"time"

	"example.com/envconfig"
)

type Config struct {
	Listen   string        `env:"SHOW_LISTEN" default:":8080"`
	Replicas int           `env:"SHOW_REPLICAS" default:"2"`
	Timeout  time.Duration `env:"SHOW_TIMEOUT" default:"5s"`
	Debug    bool          `env:"SHOW_DEBUG"`
	Regions  []string      `env:"SHOW_REGIONS" required:"true"`
	APIToken string        `env:"SHOW_API_TOKEN" required:"true"`
}

func main() {
	var cfg Config
	if err := envconfig.Load(&cfg, nil); err != nil {
		fmt.Fprintln(os.Stderr, "showconfig: configuration errors:")
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	fmt.Println("listen:", cfg.Listen)
	fmt.Println("replicas:", cfg.Replicas)
	fmt.Println("timeout:", cfg.Timeout)
	fmt.Println("debug:", cfg.Debug)
	fmt.Println("regions:", strings.Join(cfg.Regions, ","))
	fmt.Printf("api_token: %d characters\n", len(cfg.APIToken))
}
