# 15 Platform engineering: drills

Tooling other teams depend on. The question behind this set: how do you support teams that
all use different setups? Treat the tooling as a product with a contract (an API spec, a
versioned SDK or CLI, pinned dependencies), release it with semver, a changelog and a
deprecation policy, make the paved path the easy path, and measure who uses it.

These are **build** exercises: nothing is broken up front. Each README is a spec; `verify.sh`
grades the behaviour from the outside, so any design that meets the spec passes. Same rules
as the rest of the course: no AI assistance, narrate, `verify.sh` is the grade.

## The exercises, in order

| # | Exercise | Topic | Language | Builds on | Budget |
| --- | --- | --- | --- | --- | --- |
| p1 | [Is this API change breaking?](p1-api-breaking-changes/) | compatibility | Python | | ~60m |
| p2 | [A Go client library for the deploy API](p2-go-sdk-client/) | SDKs from a contract | Go | p1's spec | ~3h |
| p3 | [Release it like other teams depend on it](p3-sdk-release/) | versioning, deprecation | Go, git | p2 | ~2h |
| p4 | [One launcher, every team's pinned tools](p4-toolenv-cli/) | CLIs and toolchains | Go or Bash | | ~3h |
| p5 | [Version the Jenkins shared library](p5-jenkins-lib-release/) | shared CI libraries | Groovy | the starter library setup.sh creates | ~2.5h |
| p6 | [A policy gate for the module library](p6-tf-module-policy/) | IaC module libraries | Python or Bash | the module library setup.sh creates | ~1.5h |
| p7 | [A golden-path template for new services](p7-golden-path-template/) | golden paths | any | p5's pinned library | ~2h |
| p8 | [Who actually uses the platform?](p8-adoption-report/) | adoption and support | Python | p4's audit log format | ~50m |

About 16 hours in all.

## Where your code goes

| Exercise | Your code | Override |
| --- | --- | --- |
| p1, p8 | `solve.py` in the exercise directory | |
| p2, p3 | `~/src/shipit-go` (a git repo, `module go.example.com/shipit`) | `SHIPIT_SDK_DIR` |
| p4 | `~/src/toolenv` | `TOOLENV_DIR` |
| p5 | `p5-jenkins-lib-release/work/jenkins-shared-lib`, on a branch, released as tags | `JENKINS_LIB_DIR` |
| p6 | `p6-tf-module-policy/work/tf-modules/scripts/check-modules.py` (or `.sh`) | `TF_MODULES_DIR` |
| p7 | `~/src/service-template` | `TEMPLATE_DIR` |

Verifiers that build your code work on a scratch copy (or on `git archive` of your tags), so
they never change your working tree. Shared helpers live in `lib/sdk.sh`; `lib/modproxy` is a
tiny Go module proxy p3 uses to serve your tags.

## Prerequisites

- Python 3 (all), Docker (p4, p5), make and curl (p5, p7).
- **Go 1.26+** for p2, p3, p7 (and p4 if you write it in Go): oapi-codegen v2.9 needs 1.26 to
  build.
- Network for the first `go mod download` and the first `docker pull` (busybox, groovy).
  Nothing here touches a cloud account, and nothing costs money.
