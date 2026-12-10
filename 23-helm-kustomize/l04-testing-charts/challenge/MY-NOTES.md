# l04 notes

## What each layer of my gate catches, and what it can't

| Layer | Catches | Misses |
|---|---|---|
| `helm lint --strict` | | |
| `helm template` + kubeconform | | |
| `helm unittest` (or golden files) | | |
| `helm test` | | |

## Which values sets I render in CI, and why the defaults alone aren't enough

## Why kubeconform needs a Kubernetes version, and what happens to CRDs

## Unit tests vs golden files: what I chose and how I'd keep it from rotting

## The old chart test: why it could never fail

## Hook delete policies: what each one does, and why I kept failed pods

## How this would run in a real pipeline (where, how fast, what blocks a merge)
