# Platform SDK: release it like other teams depend on it

**Budget:** ~2h  ·  **Needs:** Go 1.26+, git
**Module:** [15 Platform engineering](../../README.md)  ·  **Lesson:** [f05](../../../00-fundamentals/f05-go-toolchain/)

## The ask

From the platform lead:

> Billing pinned shipit-go v1.0.0 and won't touch it. Search wants a list call and better
> retry control. And `WithMaxRetries` was a mistake: we want one `RetryPolicy`. Do it without
> breaking billing, give everyone a release's notice, then remove it in the next major.
> Teams should read what changed in a changelog, not in a diff.

You release the p2 SDK three times. Nothing is published anywhere: `verify.sh` turns your
tags into a **file-system module proxy** and builds the modules in `consumers/` against it,
by version, the way other teams would.

## The releases

All in `$SHIPIT_SDK_DIR` (default `~/src/shipit-go`), as git tags:

| Tag | Module path | What changes |
| --- | --- | --- |
| `v1.0.0` | `go.example.com/shipit` | p2 as it stands. `Version = "1.0.0"` |
| `v1.1.0` | `go.example.com/shipit` | **Add** `func (c *Client) ListDeployments(ctx, ListOptions) ([]Deployment, error)`, `type ListOptions struct{ Service string; Limit int }`, `type RetryPolicy struct{ MaxRetries int; MaxBackoff time.Duration }`, `func WithRetryPolicy(RetryPolicy) Option`. **Deprecate** `WithMaxRetries` (it keeps working). Nothing removed or changed. `Version = "1.1.0"` |
| `v2.0.0` | `go.example.com/shipit/v2` | **Remove** `WithMaxRetries`. `Version = "2.0.0"` |

- `Version` must equal the tag (without the `v`) at every tag.
- A deprecation is a doc-comment paragraph starting `Deprecated:` that names the replacement
  (go.dev/wiki/Deprecated). gopls, staticcheck and `go doc` all read it.
- v2 can be a major *branch* (change `go.mod` on main) or a major *subdirectory* (`v2/go.mod`).
  Either passes. Know the trade-off: go.dev/blog/v2-go-modules.
- `CHANGELOG.md` in [Keep a Changelog 1.1.0](https://keepachangelog.com/en/1.1.0/) format, at
  the `v2.0.0` tag: `## [2.0.0] - YYYY-MM-DD`, `## [1.1.0] - ...`, `## [1.0.0] - ...`, with a
  `### Deprecated` entry under 1.1.0 and a `### Removed` entry under 2.0.0 that both name
  `WithMaxRetries`. Add a support window for v1 in prose; that's your deprecation policy.

The p2 acceptance test imports `go.example.com/shipit`, so it grades v1. To re-grade p2 after
v2 lands, `git checkout v1.1.0` first.

## What verify.sh checks

1. The three tags exist and each is a valid module version (v2 has the `/v2` path).
2. `consumers/v1.0` (the whole v1.0.0 API), `consumers/v1.1` and `consumers/v2` build against
   their tag, and each prints the right `Version`.
3. `consumers/v1.0` upgraded with `go get go.example.com/shipit@v1` still builds, lands on your
   newest v1 (never v2), and `go doc` shows `WithMaxRetries` as Deprecated there.
4. `consumers/v2-removed` must **fail** to build: v2 no longer has `WithMaxRetries`.
5. `consumers/both` imports v1 and v2 in one binary.
6. The changelog sections above.

It uses a clean module cache, so nothing you built locally can stand in for a release.

## Read first

- go.dev/doc/modules/version-numbers and go.dev/doc/modules/release-workflow.
- go.dev/blog/v2-go-modules (major branch vs subdirectory).
- go.dev/ref/mod: the GOPROXY protocol (`@v/list`, `.info`, `.mod`, `.zip`), `retract`,
  module `// Deprecated:` comments, GOPRIVATE vs GONOSUMDB.
- semver.org (and its FAQ on deprecation: a deprecation ships in a minor release).
- *Software Engineering at Google*, ch 21 Dependency Management (why semver is "a lossy
  summary of the perceived risk") and ch 15 Deprecation.

## Rules

- **No AI assistance.** Before tagging, write in MY-NOTES.md what a billing engineer sees
  at each step.
- Don't move or delete a tag once `verify.sh` has seen it. If you tag something wrong, tag a
  new patch version, and say in MY-NOTES what `retract` would do for real users.

## Done when

`verify.sh` prints PASS **and** you can answer: why does Go put the major version in the
import path; what does a team on v1.0.0 have to do to get v1.1.0 (nothing but `go get`) and
v2 (change imports); and how long you'd keep fixing v1, and where you'd write that down.
