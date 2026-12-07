# Platform SDK: one launcher, every team's pinned tools

**Budget:** ~3h  ·  **Needs:** Docker, Python 3
**Module:** [15 Platform engineering](../../README.md)  ·  **Lesson:** [f05](../../../00-fundamentals/f05-go-toolchain/)

## The ask

From the platform lead:

> Payments runs Terraform 1.5 on Macs, data runs 1.9 in WSL, and the SREs have a folder of
> `run.sh` wrappers, one per tool, each slightly different. I don't want to force anyone onto
> one laptop setup. Give me one launcher: each repo pins its own tool images in a file, the
> launcher runs the pinned image against the repo, refuses floating tags, makes you confirm
> anything destructive in prod, and writes an audit line every time.

A common pattern is a folder of `run.sh` scripts, one Docker-wrapped launcher per tool
(`docker run --rm -v "$PWD:/work" -w /work hashicorp/terraform:latest "$@"`). This drill turns
that into a single versioned CLI that many teams share. If you have such wrappers, read two
first and note what's duplicated between them and what's pinned (or, like `:latest`, isn't).

## What you build

Your own repo, `~/src/toolenv` by default (`export TOOLENV_DIR=...`). If it has
a Makefile with a `build` target, `verify.sh` runs `make build` and uses `bin/toolenv`;
otherwise it runs an executable `toolenv` at the repo root.

### `.toolenv`: the per-repo pin file

```
# lines are  <tool> = <image>   (spaces around = allowed; # starts a comment)
terraform=registry.example/tools/terraform:1.9.8
kubectl = registry.example/tools/kubectl@sha256:<64 hex>
```

Found by walking up from the current directory, like git finds `.git`. That directory is
the **project root**.

### Commands

| Command | Behaviour |
| --- | --- |
| `toolenv version` | prints `toolenv X.Y.Z`, exit 0 |
| `toolenv run [--yes] <tool> [args...]` | `docker run --rm` the pinned image with the project root mounted at `/work`, working directory `/work/<path of cwd under the root>`, and runs `<tool> args...` in it. Args reach the tool byte for byte (spaces, `;`, `$`). `--yes` is the launcher's flag and never reaches the tool |

### Exit codes (a contract: scripts and CI depend on them)

| Code | When |
| --- | --- |
| the tool's own | it ran: 0 or whatever it exited with |
| 2 | usage error |
| 3 | refused: the image has no tag, or the tag is `latest` (a digest `@sha256:` is fine) |
| 4 | not configured: no `.toolenv` above cwd, or the tool isn't in it |
| 6 | blocked by the safety gate |

### Safety gate

When `TOOLENV_ENV=prod` and any argument is exactly `apply`, `destroy` or `delete`, the tool
runs only with `--yes`, or after a typed confirmation **when stdin is a terminal**. With no
terminal and no `--yes`: exit 6, the tool never starts. Read-only commands aren't gated.

### Audit log

Every `run` attempt (ran, failed, refused, blocked, not configured) appends exactly one JSON
line to `$TOOLENV_AUDIT_LOG` (default `~/.local/state/toolenv/audit.jsonl`):

| Field | Value |
| --- | --- |
| `time` | RFC 3339 UTC, ending `Z` |
| `user` | `$USER` |
| `tool`, `args` | the tool name and its exact argv, as a JSON array |
| `image` | the image as written in `.toolenv` (`""` if none) |
| `cwd` | the directory you ran it from |
| `env` | `$TOOLENV_ENV` or `""` |
| `result` | `ok` (ran, exit 0), `error` (ran and failed, or not configured), `refused`, `blocked` |
| `exit` | the launcher's exit code |
| `toolenv_version` | same string `version` prints |

`version` doesn't write a line. p8 reads these lines for adoption metrics.

## Setup

```bash
./setup.sh        # builds toolenv-test/fake:1.0.0, :1.1.0 and :latest from busybox
```

The fake image has `terraform`, `kubectl` and `aws` commands that print their version, the
working directory and their args, and exit 7 when the first arg is `fail`.

## Grading

```bash
./verify.sh
```

Builds your launcher from a scratch copy and runs it in scratch projects: pins per tool, a
subdirectory, hostile args, `:latest` and untagged refused, unconfigured tools, exit-code
passthrough, the prod gate with and without `--yes`, a pin bump, and the audit log after
every call.

## Read first

- *Powerful Command-Line Applications in Go* (Gerardi), ch 7 (Cobra) and ch 11 (Distributing
  Your Tool). Cobra is optional here: `flag` and `os.Args` are enough.
- Go `os/exec` (`Cmd.Run`, `ExitError.ExitCode()`), `encoding/json`, `os.Stdin.Stat()` for
  "is this a terminal".
- Kubernetes docs, "Images": tags move, digests don't.
- containers.dev and mise.jdx.dev: the other two answers to "every team has a different
  setup" (devcontainers; per-repo tool versions on the host). Know when you'd pick each.

## Rules

- **No AI assistance.** Write the exit-code table from memory before you start.

## Done when

`verify.sh` prints PASS **and** you can explain how this differs from a folder of per-tool
wrapper scripts: what you'd keep, and what one shared, versioned launcher with per-repo pins
changes for teams whose setups differ.

## Cleanup

```bash
./teardown.sh
```
