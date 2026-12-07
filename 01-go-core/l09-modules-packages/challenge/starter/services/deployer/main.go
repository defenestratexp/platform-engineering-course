// Command deployer prints the rollout plan for a set of targets.
package main

import (
	"flag"
	"fmt"
	"os"
	"strings"
	"time"

	"example.com/platform/libs/health/internal/probe"
	"example.com/platform/services/deployer/config"
	"example.com/platform/services/deployer/plan"
)

func main() {
	targets := flag.String("targets", "", "comma-separated targets to deploy to (required)")
	strategy := flag.String("strategy", "rolling", "rolling, canary or all-at-once")
	region := flag.String("region", "", "region (default: $DEPLOYER_REGION, else local)")
	check := flag.String("check", "", "host:port to health-check after planning")
	flag.Parse()

	var names []string
	for _, t := range strings.Split(*targets, ",") {
		if t = strings.TrimSpace(t); t != "" {
			names = append(names, t)
		}
	}

	cfg, err := config.New(*region, *strategy)
	if err != nil {
		fmt.Fprintln(os.Stderr, "deployer:", err)
		os.Exit(2)
	}
	steps, err := plan.Build(cfg, names)
	if err != nil {
		fmt.Fprintln(os.Stderr, "deployer:", err)
		os.Exit(2)
	}

	fmt.Println("region:", cfg.Region)
	fmt.Println("strategy:", cfg.Strategy)
	var delays []string
	for _, d := range cfg.Retry.Delays() {
		delays = append(delays, d.String())
	}
	fmt.Println("backoff:", strings.Join(delays, " "))
	for i, s := range steps {
		fmt.Printf("step %d: %s\n", i+1, s)
	}

	if *check != "" {
		status := "up"
		if err := probe.TCP(*check, 2*time.Second); err != nil {
			status = "down"
		}
		fmt.Printf("check %s: %s\n", *check, status)
		if status != "up" {
			os.Exit(3)
		}
	}
}
