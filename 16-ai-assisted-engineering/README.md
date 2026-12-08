# 16 AI-assisted engineering and agents

Building agents and tools in Go, agentic coding workflows, guardrails for AI in platform
work, spec-driven agentic workflows, and governing AI across an organisation.
*(Blackwell; Patil & Patil; Isberg; Crocker)*

The setting: you have joined a platform team whose remit now includes AI developer
tooling for about 400 services. Teams want agents that triage incidents, coding agents
that know the platform, and a way to plug both into the platform's own data. Security
wants to know what stops those agents from doing damage. The lessons treat a model as
an unreliable, non-deterministic network dependency with a strange interface, and build
the engineering around it: a robust client, an agent loop, a tool server every agent can
use, and the policy layer that makes an agent safe to run.

Everything here is vendor-neutral. The model API is a small, generic JSON-over-HTTP shape
(the shapes of the hosted LLM APIs differ in detail, not in kind), and every challenge
runs **offline, with no API key and no real model**, against a scripted fake.

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [LLM fundamentals for engineers: tokens, context windows, sampling, structured output, tool calling, streaming, cost, latency, failure modes](l01-llm-fundamentals-for-engineers/) | build: a Go model client with retries that honour `Retry-After`, per-attempt timeouts, SSE streaming, and JSON-Schema validation with a bounded repair loop | Go 1.25+ |
| l02 | [Building an agent loop: tools, errors, budgets, context, parallel tool calls, tracing, evals](l02-building-an-agent-loop/) | build: an ops triage agent with four local tools, an allowlist, an approval gate, a step budget, bounded parallelism and a JSONL trace | Go 1.25+ |
| l03 | [MCP and tool servers: hosts, clients, servers, tools and resources, JSON-RPC, transports, the stateless 2026-07-28 revision, read-only platform tools](l03-mcp-and-tool-servers/) | build: a read-only service-catalog MCP server over stdio, graded by a hidden MCP client | Go 1.25+ |
| l04 | [Guardrails and safe agentic workflows: prompt injection, excessive agency, exfiltration, redaction, approval, audit, sandboxing, agentic coding on teams](l04-guardrails-and-safe-agentic-workflows/) | harden: put the ops agent behind a policy layer that survives injection, exfiltration and unapproved changes, with legitimate tasks still working | Go 1.25+ |
| l05 | [Spec-driven agentic workflows: intent as the source of truth, requirements, design and tasks, acceptance criteria as tests, task DAGs, human checkpoints, adversarial review, prompt lineage, when agentic coding fails](l05-spec-driven-agentic-workflows/) | build: a spec runner that validates a Markdown spec (traceability, duplicate IDs, cycles), schedules its task graph with bounded parallelism and approval checkpoints, and builds a traceability matrix and a lineage record from a git log export | Go 1.25+ |
| l06 | [Governing AI in platform teams: org standards and rules-file evals, risk tiers and provenance, review policy, the org bottleneck, measuring impact without vanity metrics, cost control, data boundaries](l06-governing-ai-in-platform-teams/) | analyse and decide: compare AI-assisted and other changes per risk tier (change failure rate, review time, rework, violations, cost per accepted change) from a quarter of PR, deploy and incident data, then write the policy recommendation the numbers support | Go 1.25+ |

Order: l01 to l06. Each builds on the previous one's ideas; the code in each challenge
is self-contained, so a later challenge doesn't need your earlier solution. l05 and l06
need no model at all: they are about the engineering and governance around agents.

More lessons may be added here as later books in the reading list are covered (agent
evaluation in depth and retrieval).

## How the challenges work

Same contract as every challenge in the course: `./setup.sh` copies `starter/` to
`work/` (git-ignored), you work only in `work/`, and `./verify.sh` exits `0` pass, `1`
fail, `2` not runnable. Standard library only; `verify.sh` sets `GOTOOLCHAIN=local` and
`GOPROXY=off`, so nothing is downloaded.

### The fake model

[`lib-fakellm/`](lib-fakellm/) is a deterministic stand-in for a hosted LLM API, written
in Go with the standard library. It serves `POST /v1/generate`, checks each request the
way a real API would (message roles, every tool call answered exactly once, no
duplicate tool names), and replies from a script: text, tool calls, malformed JSON,
refusals, truncation, slow responses, `429` with `Retry-After`, `5xx`, SSE streams (whole
or cut off mid-event), and tool calls driven by whatever text you put in the scripts,
prompt injections included. It records every request, so tests can check exactly what
your code sent.

- The l01, l02 and l04 challenges copy `fakellm.go` into `work/internal/fakellm/` so your
  own tests can script conversations; the hidden tests use the same package.
- To poke at it by hand: `cd lib-fakellm && go run ./cmd/fakellm -script scenarios/hello.json`
  serves on `127.0.0.1:8099`; l01's "Try it" walks through the scenarios.

Real models are not deterministic, cost money and need credentials; none of that helps
you learn to handle what they do. The fake makes every failure mode reproducible, which
is also how you should test agent code at work.

## Prerequisites

- [02 Go concurrency](../02-go-concurrency/), especially
  [l03](../02-go-concurrency/l03-context-cancellation/) (context and cancellation) and
  [l04](../02-go-concurrency/l04-concurrency-patterns/) (bounded worker pools): l01's
  timeouts and l02's parallel tool calls.
- [03/l05](../03-go-devops-tooling/l05-automating-commands/): running and supervising
  processes, which l03's stdio transport and l04's sandboxing build on.
- [03/l07](../03-go-devops-tooling/l07-designing-for-failure/): retries, backoff and
  jitter, applied to a model API in l01.
- [11/l01](../11-devsecops/l01-threat-modeling-and-controls/): threat modelling and
  controls, applied to agents in l04.
- [12/l03](../12-observability/l03-logs-and-traces/): structured logs and traces; l02
  traces every agent step.
- [15/l03](../15-platform-engineering/l03-measuring-platforms/): DORA, SPACE and
  Goodhart's law, used in l04 to measure agentic coding without vanity metrics and in
  l06 to compare AI-assisted changes with the rest.
- [10/l01](../10-cicd-gitops/l01-pipeline-design/): required checks and pipeline
  design, which l05's gates and l06's review routing rely on.
