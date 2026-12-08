// Command apitool is a small client of the Kubernetes API with three subcommands:
//
//	apitool bump  --namespace NS --name CM [--key count]
//	apitool apply --namespace NS --manager NAME [--force] FILE
//	apitool watch --namespace NS --selector SEL --since RV --count N
//
// Every subcommand also takes --kubeconfig PATH and --context NAME (default: the
// DRILL_KUBE_CONTEXT environment variable, else the kubeconfig's current context).
//
// The flag parsing, the kubeconfig loading and the exit codes are done for you. The three
// functions you write are bump (bump.go), apply (apply.go) and watchCmd (watch.go). The
// contract for each is in their doc comments and in ../README.md.
//
// Exit codes: 0 success, 1 any failure, 2 usage error, 3 when the returned error wraps
// ErrConflict (apply) or ErrExpired (watch).
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"syscall"

	"k8s.io/client-go/rest"
	"k8s.io/client-go/tools/clientcmd"
)

var (
	// ErrConflict is wrapped by apply when the server refuses an apply because another
	// field manager owns a field with a different value, and --force was not given.
	ErrConflict = errors.New("field manager conflict")
	// ErrExpired is wrapped by watchCmd when the server can no longer serve the
	// requested resourceVersion (410 Gone / "too old resource version").
	ErrExpired = errors.New("resourceVersion is too old")
	// errNotImplemented is what the stubs return until you write them.
	errNotImplemented = errors.New("not implemented yet")
)

func main() { os.Exit(run(os.Args[1:])) }

func usage() {
	fmt.Fprintln(os.Stderr, `usage:
  apitool bump  --namespace NS --name CM [--key count]
  apitool apply --namespace NS --manager NAME [--force] FILE
  apitool watch --namespace NS --selector SEL --since RV --count N
common flags: --kubeconfig PATH --context NAME`)
}

func run(args []string) int {
	if len(args) == 0 {
		usage()
		return 2
	}
	cmd := args[0]
	fs := flag.NewFlagSet(cmd, flag.ContinueOnError)
	kubeconfig := fs.String("kubeconfig", "", "path to a kubeconfig (default: $KUBECONFIG or ~/.kube/config)")
	kctx := fs.String("context", os.Getenv("DRILL_KUBE_CONTEXT"), "kubeconfig context to use")
	ns := fs.String("namespace", "default", "namespace to work in")

	var name, key, manager, selector, since string
	var force bool
	var count int
	switch cmd {
	case "bump":
		fs.StringVar(&name, "name", "", "ConfigMap name")
		fs.StringVar(&key, "key", "count", "data key holding the integer")
	case "apply":
		fs.StringVar(&manager, "manager", "apitool", "field manager name")
		fs.BoolVar(&force, "force", false, "take ownership of conflicting fields")
	case "watch":
		fs.StringVar(&selector, "selector", "", "label selector")
		fs.StringVar(&since, "since", "", "resourceVersion to start after")
		fs.IntVar(&count, "count", 1, "exit after this many events")
	default:
		usage()
		return 2
	}
	if err := fs.Parse(args[1:]); err != nil {
		return 2
	}

	cfg, err := loadConfig(*kubeconfig, *kctx)
	if err != nil {
		fmt.Fprintln(os.Stderr, "apitool: loading kubeconfig:", err)
		return 1
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	switch cmd {
	case "bump":
		if name == "" {
			usage()
			return 2
		}
		err = bump(ctx, cfg, *ns, name, key)
	case "apply":
		if fs.NArg() != 1 {
			usage()
			return 2
		}
		err = apply(ctx, cfg, *ns, fs.Arg(0), manager, force)
	case "watch":
		if since == "" || count < 1 {
			usage()
			return 2
		}
		err = watchCmd(ctx, cfg, *ns, selector, since, count, os.Stdout)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "apitool:", err)
		if errors.Is(err, ErrConflict) || errors.Is(err, ErrExpired) {
			return 3
		}
		return 1
	}
	return 0
}

// loadConfig builds a *rest.Config the same way kubectl does: the default loading rules
// ($KUBECONFIG, then ~/.kube/config), an explicit path if one is given, and an optional
// context override.
func loadConfig(path, kctx string) (*rest.Config, error) {
	rules := clientcmd.NewDefaultClientConfigLoadingRules()
	if path != "" {
		rules.ExplicitPath = path
	}
	overrides := &clientcmd.ConfigOverrides{CurrentContext: kctx}
	return clientcmd.NewNonInteractiveDeferredLoadingClientConfig(rules, overrides).ClientConfig()
}
