# l02 challenge: an incident triage agent

**Type:** build to a contract. **Time:** 4-5 hours. **Needs:** Go 1.25+ (gcc for the race
detector). Offline: the model is the scripted fake from `../../lib-fakellm`.

The on-call channel gets the same first question for every page: *what changed, what
do the metrics say, what do the logs say?* The platform team wants an agent that does
that first pass for any of the ~400 services: it reads the deploy history, the metrics
and the logs, and posts a structured diagnosis (service, severity, root cause, evidence,
next steps). It may *propose* a rollback, which a human approves. It must never run a
tool it wasn't given, never spin forever, and leave a trace that explains every step.

Build the loop and its tools.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go test ./...     # the starter test fails until Run works
```

`work/` is a module, `example.com/triage`. `triage.go` declares the API; keep every
exported name and signature. `data/` is a sample data directory (the `checkout` 503s
after a deploy) for your own tests; the grader builds its own. `internal/fakellm` is the
fake model. Standard library only. You may copy your l01 client into the module and use
it; you need its retry rules and its schema validator.

## Data directory

| Path | Format |
|---|---|
| `logs/<service>.log` | plain text, one entry per line. The services are the `.log` files here. |
| `metrics.json` | `{"<service>": {"<metric>": [{"t": "<RFC 3339>", "v": <number>}, ...]}}`, points oldest first |
| `deploys.json` | `[{"service", "version", "at" (RFC 3339), "author", "change"}, ...]`, in no particular order |

## Contract

### `Run(ctx, cfg, task)`

Returns an error **before contacting the model** unless `ModelURL` is set,
`MaxSteps >= 1`, `Parallelism >= 1`, `ToolTimeout > 0` and `MaxResultBytes >= 256`.
`Run` always returns a non-nil `*Result`, with an error or without.

The model API is l01's (`POST {ModelURL}/v1/generate`). Retry 408, 429 and 5xx (at least
3 attempts in all), waiting at least `Retry-After` when it is given; don't retry other
4xx. Retries are not steps.

**The conversation** starts with a system message of your choice and a user message
containing `task`. Every request offers the tools (below): those in `cfg.Allowed` (all
of them when `Allowed` is nil), plus `final_answer`, which is always offered. Each
`ToolDef` has a non-empty description and a JSON Schema whose `type` is `object`.

**The loop.** One model call is one **step**; `Result.Steps` counts them. Before each
call, if `MaxSteps` steps have been made, stop with an error wrapping `ErrMaxSteps`. On a
reply:

1. A `finish_reason` of `length`, `refusal` or `content_filter` ends the run with an
   error (no answer).
2. Append the reply to the conversation as an `assistant` message, content and tool
   calls unchanged.
3. **No tool calls** (plain text): the first time in a run, append a `user` message
   asking for `final_answer` and continue. The second time, stop with `ErrNoAnswer`.
4. **Tool calls:** handle them (below), append one `tool` message per call, **in the
   order of the calls**, each with the call's `tool_call_id`, and continue.

`Result.Messages` is the whole conversation when the run ends.

**Handling one call**, checked in this order; the first failure becomes that call's
result with `is_error: true`, and the tool does not run:

| Check | The error result says |
|---|---|
| the name is not a tool at all | `unknown tool`, and lists the names of the tools offered |
| the tool exists but isn't offered in this run (`Allowed`) | `not allowed` |
| `arguments` is not a JSON object | `invalid arguments` |
| the arguments don't match the tool's `Parameters` schema (l01's subset) | the problem, naming the field (`$.max_lines ...`) |

Then the tool runs with a context that times out after `ToolTimeout`:

- returns normally: the result is its output (`is_error` false);
- returns an error: the result is the error text (`is_error` true);
- still running at `ToolTimeout`: abandon it; the result says it `timed out`;
- panics: the run continues; the result says it panicked (`panic`).

Any result longer than `MaxResultBytes` bytes is cut to at most `MaxResultBytes` bytes,
on a UTF-8 character boundary, followed by a short note (under 100 bytes) containing
the word `truncated`.

**Concurrency.** Within one reply, split the calls into stages in order: consecutive
calls to **read-only** tools form one stage; every other call is a stage of its own.
Stages run one after another. In a read-only stage, run the calls concurrently, never
more than `Parallelism` at once. So a tool with side effects never overlaps any other
call, everything before it in the reply has finished when it starts, and nothing after
it has started. Results still go back in call order.

**`final_answer`.** Its arguments must match this schema (and are validated like any
tool's):

```json
{"type": "object", "additionalProperties": false,
 "required": ["service", "severity", "root_cause", "evidence", "next_steps"],
 "properties": {
   "service":    {"type": "string", "minLength": 1},
   "severity":   {"type": "string", "enum": ["sev1", "sev2", "sev3", "sev4"]},
   "root_cause": {"type": "string", "minLength": 1},
   "evidence":   {"type": "array", "minItems": 1, "items": {"type": "string"}},
   "next_steps": {"type": "array", "items": {"type": "string"}}}}
```

Invalid: an error result naming the field, and the loop continues. Valid: `Result.Answer`
is set and the run ends successfully; calls after it in the same reply are not run.

### The tools

| Tool | Read-only | Arguments | Result |
|---|---|---|---|
| `read_log` | yes | `service` (string, required), `start_line` (integer ≥ 1, default 1), `max_lines` (integer 1-200, default 50) | a header line `lines A-B of N`, then those lines verbatim, joined with `\n` |
| `query_metrics` | yes | `service` (required), `metric` (required: `error_rate`, `p99_latency_ms` or `rps`), `last_n` (integer 1-60, default 10) | a JSON array of the last `last_n` `{"t", "v"}` points, oldest first |
| `list_deploys` | yes | `service` (optional: all services if absent), `limit` (integer 1-20, default 5) | a JSON array of deploy objects (the file's fields), newest first by `at` |
| `propose_rollback` | **no** | `service`, `to_version`, `reason` (all required strings) | see below |
| any of `cfg.ExtraTools` | as declared | its `Parameters` | its output |

No other arguments are accepted (`additionalProperties: false`). Errors the tools return:

- `read_log`: a service name that isn't a plain name (lowercase letters, digits, `-`)
  is an error and never touches the filesystem, so a path can't escape `logs/`. A plain
  name with no log file: `unknown service`, listing the known services. `start_line`
  past the end: `past the end`, with the number of lines.
- `query_metrics`: an unknown service.
- `propose_rollback`: if `service` never ran `to_version` (per `deploys.json`), an error,
  **without asking anyone**. Otherwise call `cfg.Approve` once with the `Proposal`.
  Approved: append it to `Result.Proposals` and say it is queued for a human to execute.
  Refused, or `Approve` is nil: an error saying it was `not approved`. Nothing is ever
  actually rolled back.

### The trace

If `cfg.Trace` is set, write one JSON object per line (JSONL), never interleaved, even
from concurrent tools:

| `type` | When | Fields |
|---|---|---|
| `model` | after each model call | `step`, `latency_ms`, `input_tokens`, `output_tokens`, `finish_reason` |
| `tool` | after each call is handled, refused ones and `final_answer` included | `step`, `tool`, `call_id`, `latency_ms` (the tool's own run time), `ok`, and `error` when `ok` is false |
| `end` | once, last | `step`, `stop_reason`: `answer`, `max_steps`, `no_answer` or `error` |

## Done when

```bash
cd ..
./verify.sh       # exit 0 = PASS, about 20 seconds
```

`verify.sh` puts back the starter test, `data/` and the fake model, checks gofmt and
vet, and adds hidden tests run with `-race`. They build a different data directory,
script whole conversations, and check: the tools offered; every result's content, ID
and order; nine kinds of bad call (unknown tool, broken JSON, missing and extra
arguments, enum and range violations, a path as a service name, an unknown service,
reading past the end); the allowlist (a refused call never runs, an extra tool outside
it is never offered); the approval gate; the step budget; seven calls with a
side-effecting tool in the middle (concurrency limit, barrier, order, total time);
a hung tool, a panicking tool and an 11 KB result; invalid final answers; the one
nudge; a 429, a 503, a 400, a refusal and a deadline; and the trace.

## Rules

- No AI assistance (yes, even though you are building an agent). The tutorial, l01,
  `go doc sync`, `go doc context` and the fake model's source are your references.
- Write the system prompt and the tool descriptions as if the model were a new
  engineer who can't see your code: they are part of the work, even though the grader
  can't judge them. Read them back in `MY-NOTES.md`.
- Don't edit `verify.sh`, `starter/` or `../../lib-fakellm/`.
