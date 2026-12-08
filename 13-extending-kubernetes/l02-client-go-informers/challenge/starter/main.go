// Command inventory is a controller: it keeps ConfigMap "inventory" in one namespace
// up to date with a summary of the Deployments there that opt in with a label.
//
//	inventory --namespace NS [--kubeconfig PATH] [--context NAME]
//
// It runs until SIGINT or SIGTERM. The contract is on run (controller.go) and in
// ../README.md. main is done for you; write run and whatever it needs.
package main

import (
	"context"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"syscall"

	"k8s.io/client-go/kubernetes"
	"k8s.io/client-go/rest"
	"k8s.io/client-go/tools/clientcmd"
)

func main() {
	kubeconfig := flag.String("kubeconfig", "", "path to a kubeconfig (default: $KUBECONFIG or ~/.kube/config)")
	kctx := flag.String("context", os.Getenv("DRILL_KUBE_CONTEXT"), "kubeconfig context to use")
	ns := flag.String("namespace", "", "namespace to manage (required)")
	flag.Parse()
	if *ns == "" {
		fmt.Fprintln(os.Stderr, "inventory: --namespace is required")
		os.Exit(2)
	}

	cfg, err := loadConfig(*kubeconfig, *kctx)
	if err != nil {
		fmt.Fprintln(os.Stderr, "inventory: loading kubeconfig:", err)
		os.Exit(1)
	}
	cs, err := kubernetes.NewForConfig(cfg)
	if err != nil {
		fmt.Fprintln(os.Stderr, "inventory:", err)
		os.Exit(1)
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if err := run(ctx, cs, *ns); err != nil && ctx.Err() == nil {
		fmt.Fprintln(os.Stderr, "inventory:", err)
		os.Exit(1)
	}
}

func loadConfig(path, kctx string) (*rest.Config, error) {
	rules := clientcmd.NewDefaultClientConfigLoadingRules()
	if path != "" {
		rules.ExplicitPath = path
	}
	overrides := &clientcmd.ConfigOverrides{CurrentContext: kctx}
	return clientcmd.NewNonInteractiveDeferredLoadingClientConfig(rules, overrides).ClientConfig()
}
