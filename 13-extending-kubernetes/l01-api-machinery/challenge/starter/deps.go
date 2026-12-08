package main

// The challenge ships client-go and its dependencies in vendor/ so the grade builds
// offline (-mod=vendor). These blank imports keep every package you might need in the
// vendored set. Leave this file alone; an import you need that is not here (or already
// imported by the starter) will fail with "cannot find module providing package".
import (
	_ "k8s.io/apimachinery/pkg/api/errors"
	_ "k8s.io/apimachinery/pkg/api/meta"
	_ "k8s.io/apimachinery/pkg/apis/meta/v1"
	_ "k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	_ "k8s.io/apimachinery/pkg/runtime/schema"
	_ "k8s.io/apimachinery/pkg/types"
	_ "k8s.io/apimachinery/pkg/util/wait"
	_ "k8s.io/apimachinery/pkg/util/yaml"
	_ "k8s.io/apimachinery/pkg/watch"
	_ "k8s.io/client-go/discovery"
	_ "k8s.io/client-go/discovery/cached/memory"
	_ "k8s.io/client-go/dynamic"
	_ "k8s.io/client-go/kubernetes"
	_ "k8s.io/client-go/restmapper"
	_ "k8s.io/client-go/tools/watch"
	_ "k8s.io/client-go/util/retry"
	_ "sigs.k8s.io/yaml"
)
