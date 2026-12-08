// Command tenant-operator runs the TenantNamespace controller out of cluster, with your
// kubeconfig's credentials:
//
//	tenant-operator [--kubeconfig PATH] [--context NAME] [--registry-namespace m13-l04]
//
// main is done for you: it builds the scheme, the manager (no metrics server, no health
// endpoints, no leader election: one copy on a laptop), and the reconciler. Write the
// reconciler in internal/controller.
package main

import (
	"flag"
	"os"

	"k8s.io/apimachinery/pkg/runtime"
	clientgoscheme "k8s.io/client-go/kubernetes/scheme"
	"k8s.io/client-go/tools/clientcmd"
	"k8s.io/klog/v2/textlogger"
	ctrl "sigs.k8s.io/controller-runtime"
	metricsserver "sigs.k8s.io/controller-runtime/pkg/metrics/server"

	tenancyv1alpha1 "example.com/tenant-operator/api/v1alpha1"
	"example.com/tenant-operator/internal/controller"
)

func main() {
	// Our own FlagSet: controller-runtime registers a --kubeconfig flag on the global one
	// when its config package loads, and defining it twice panics.
	fs := flag.NewFlagSet("tenant-operator", flag.ExitOnError)
	kubeconfig := fs.String("kubeconfig", "", "path to a kubeconfig (default: $KUBECONFIG or ~/.kube/config)")
	kctx := fs.String("context", os.Getenv("DRILL_KUBE_CONTEXT"), "kubeconfig context to use")
	registryNS := fs.String("registry-namespace", "m13-l04", "namespace of the tenant-registry ConfigMap")
	_ = fs.Parse(os.Args[1:])

	logCfg := textlogger.NewConfig(textlogger.Verbosity(0))
	ctrl.SetLogger(textlogger.NewLogger(logCfg))
	log := ctrl.Log.WithName("setup")

	rules := clientcmd.NewDefaultClientConfigLoadingRules()
	if *kubeconfig != "" {
		rules.ExplicitPath = *kubeconfig
	}
	cfg, err := clientcmd.NewNonInteractiveDeferredLoadingClientConfig(rules,
		&clientcmd.ConfigOverrides{CurrentContext: *kctx}).ClientConfig()
	if err != nil {
		log.Error(err, "loading kubeconfig")
		os.Exit(1)
	}

	scheme := runtime.NewScheme()
	if err := clientgoscheme.AddToScheme(scheme); err != nil {
		log.Error(err, "registering built-in types")
		os.Exit(1)
	}
	if err := tenancyv1alpha1.AddToScheme(scheme); err != nil {
		log.Error(err, "registering TenantNamespace")
		os.Exit(1)
	}

	mgr, err := ctrl.NewManager(cfg, ctrl.Options{
		Scheme:                 scheme,
		Metrics:                metricsserver.Options{BindAddress: "0"},
		HealthProbeBindAddress: "0",
		LeaderElection:         false,
	})
	if err != nil {
		log.Error(err, "creating the manager")
		os.Exit(1)
	}

	r := &controller.TenantNamespaceReconciler{
		Client:            mgr.GetClient(),
		Scheme:            mgr.GetScheme(),
		RegistryNamespace: *registryNS,
	}
	if err := r.SetupWithManager(mgr); err != nil {
		log.Error(err, "setting up the controller")
		os.Exit(1)
	}

	log.Info("starting the manager")
	if err := mgr.Start(ctrl.SetupSignalHandler()); err != nil {
		log.Error(err, "manager stopped with an error")
		os.Exit(1)
	}
}
