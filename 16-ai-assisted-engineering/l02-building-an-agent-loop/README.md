# l02 Building an agent loop: tools, budgets, context, traces and evals

By the end you can write the loop that turns a model into an agent, design tools a model
uses well, keep a run inside a step and cost budget, manage what goes into the context
window, run tool calls in parallel without breaking their order, trace every step of a
run, and explain how you would know whether a change made the agent better.

## Why it matters on a platform team

"Agent" sounds like magic; the code is a `for` loop of about a hundred lines. What
separates a demo from a tool 400 service teams can rely on is everything around that
loop: tools that are hard to misuse, errors the model can recover from, a budget that
stops a confused run, a trace that explains to the on-call engineer why the agent
recommended a rollback, and evals that tell you whether last week's prompt change helped
or just felt like it did. A platform team owns that machinery once, so service teams
don't each reinvent it badly.

## Concepts

### Chatbot, workflow, agent

Three ways to use a model, distinguished by **who decides the next step**:

- **Chatbot:** a person, after every reply.
- **Workflow:** your code, at fixed points. "Summarise this diff, then classify the
  summary, then post it" is three model calls in a pipeline you wrote.
- **Agent:** the model, every turn, based on what the last tool returned.

Agents earn their cost when the next step depends on what the previous one found
(triage: the deploy list decides whether you read logs or metrics next). When the steps
are known in advance, a workflow is cheaper, faster, and far easier to test. Real
systems mix them: route most alerts with a workflow and hand only the odd ones to an
agent.

### The loop

Every agent is the same four stages, repeated:

1. **Build the request:** the system prompt, the task, the conversation so far, the
   tool definitions. This is where context management happens.
2. **Call the model** (l01's client, with retries).
3. **Run the tools** it asked for, and append one result per call.
4. **Decide:** a final answer ends the run; otherwise check the budgets and go again.

In this module's shape:

```go
for step := 1; ; step++ {
    if step > cfg.MaxSteps {
        return res, ErrMaxSteps
    }
    reply, err := model.Generate(ctx, Request{Messages: history, Tools: defs})
    if err != nil {
        return res, err
    }
    history = append(history, reply.Message)       // the ask, before the answers
    if len(reply.Message.ToolCalls) == 0 {
        // prose instead of a final answer: nudge, or stop
    }
    for _, call := range reply.Message.ToolCalls {
        out, isErr := runTool(ctx, call)           // validate, run, cap
        history = append(history, Message{Role: "tool", ToolCallID: call.ID,
            Content: out, IsError: isErr})
    }
}
```

When an agent misbehaves, ask which stage failed. Never stops: stage 4. Forgets what it
read: stage 1. Runs the wrong thing: stage 3's validation. Gives up on a 429: stage 2.

The older name for this pattern is **ReAct** (reason, act, observe): the model wrote
"Thought: ... Action: ..." as text that the harness parsed. Modern APIs return
structured tool calls instead, but the cycle is the same.

### Tools are an API for a reader who can't see your code

The model only knows a tool's **name, description and schema**. Design them like a
public API for a new colleague who won't ask questions:

- **Narrow and typed.** `read_log(service, start_line, max_lines)` beats `run_shell(cmd)`.
  A shell is flexible, but your harness can't reason about a string of shell: it can't
  tell a read from a delete, refuse a path outside the workspace, or cap the output.
  Narrow tools make l04's guardrails possible.
- **Shaped around the agent's questions**, not your existing endpoints. "Recent deploys
  of this service, newest first" is one call; "list releases, then fetch each" is five
  turns of a model doing pagination.
- **Separate tools over one `action` argument.** `manage_service(action: "restart" |
  "scale" | "describe", ...)` forces two decisions and a schema full of fields that
  apply only sometimes.
- **Enums, bounds and defaults** in the schema (`metric` is one of three values;
  `max_lines` is 1-200, default 50) make misuse a validation error instead of a wrong
  result.
- **Descriptions are onboarding notes:** what it returns, in what order, when *not* to
  use it, and how to get more ("use `start_line` to page").
- **Idempotent where possible**, and say which tools aren't. Mark tools **read-only**
  when they are: the harness uses that bit for parallelism (below), retries, and
  approval (l04).
- **Results cost money every turn.** A result stays in the history and is resent with
  every later request. Return the useful part (the deploys of *this* service, the last
  *n* points), cap the size, and *say* what was cut and how to get the rest.

### Errors the model can act on

A failing tool call is not a crashed program. Unknown tool, broken JSON, a missing
argument, a tool error, a timeout, even a panic: each becomes a `tool` message with
`is_error: true` and a reason, and the loop continues. The model reads it and tries
something else on the next turn, which is the agent's main advantage over a script.

The wording matters more than you'd expect:

- Name the problem precisely: `$.metric: value is not one of [error_rate
  p99_latency_ms rps]`, not `bad request`.
- Say what to do: list the valid tool names; list the known services; give the page
  range.
- Say whether retrying helps. "Timed out; the same arguments will time out again" stops
  a model from retrying the same call ten times. A vague error invites the model to
  probe for workarounds.

Some failures can't be explained back, and must end the run: the model API refusing the
request, a reply truncated mid-call, the step budget, the caller's context. Keep the
two kinds separate in your code.

Every call gets exactly **one** result with its ID, even the refused ones. Forget one
and the next request is rejected with a 400 that has nothing to do with the bug.

### Budgets and stop conditions

An agent with no limits will, eventually, loop: calling the same tool, re-reading the
same file, arguing with an error. Every loop needs:

- **A step limit** (model turns), checked before each call. Pick it from observed runs
  (if most runs finish in 4-8 turns, 15 is a sensible limit and 100 is not), and report hitting it as an
  error the caller can see, not as a silent empty answer.
- **A cost budget** for real deployments: add up `usage` from every reply (retries
  included: they were billed too) and stop before the next call would cross it.
- **A wall-clock deadline** on the context, so a run can't outlive the job that started
  it.
- **Per-tool timeouts**, because a tool that hangs blocks the whole turn.
- **A defined end:** a structured final answer through a `final_answer` tool, validated
  like any other call. Prose without a final answer gets *one* nudge; a second time
  means the model isn't going to comply, and you stop.

Return partial results with the error: the conversation so far and its cost are what
the person debugging the run needs.

### Context management

Each turn resends everything, so a long run gets slower, more expensive and, past a
point, worse (l01: lost in the middle). Tactics, cheapest first:

1. **Small results by design:** filtered, capped, paged (above).
2. **Truncation with a note** when a result is still too big. Cut on a UTF-8 boundary
   and tell the model how to get the rest.
3. **Clearing old tool results:** replace results from turns long past with a one-line
   placeholder ("read_log result removed; call again if needed"). Keep every message,
   so call/result pairs stay intact. Only do it past a size threshold: clearing too
   early makes the agent re-read the same things over and over.
4. **Trimming whole turns:** drop the oldest assistant message *together with* its tool
   results, never one without the other, and never the system prompt or the task.
5. **Summarising:** past a threshold, a separate model call condenses the older turns
   into a short record that replaces them. Keep identifiers (versions, timestamps,
   file:line references) verbatim, check the summary didn't drop them, and label it as
   a record, not as instructions.

Trim and summarise in chunks rather than one turn at a time: prompt caching (l01) only
helps if the start of the request stays identical between calls. Keep the full
conversation in your own record for debugging and evals; the policy only decides what
is *sent*.

### Parallel tool calls, without breaking order

Models often ask for several tools in one reply ("list deploys" and "query metrics").
The API only requires one result per call; *how* you run them is your choice.

Running everything concurrently is wrong: "apply the fix, then run the tests" in one
reply must not run the tests on the old code. A simple rule gets the important cases
right:

- consecutive **read-only** calls form a stage and run concurrently, bounded by a
  semaphore;
- any other call is a **barrier**: it runs alone, after everything before it, before
  everything after it;
- results go back **in the order of the calls**, so the next request is deterministic
  (exact replays in tests, stable prefixes for caching).

A bounded fan-out in Go (the pattern from [02/l04](../../02-go-concurrency/l04-concurrency-patterns/)):

```go
sem := make(chan struct{}, limit)
var wg sync.WaitGroup
for i, call := range stage {
    wg.Go(func() {
        sem <- struct{}{}
        defer func() { <-sem }()
        results[i] = run(ctx, call) // each goroutine writes only its own slot
    })
}
wg.Wait()
```

Measure before celebrating: parallel tools pay when tools wait on networks (metrics
backends, search APIs). If the time goes to the model calls, they barely matter.

### Observability: trace every step

An agent run is a distributed system with a non-deterministic component in the middle.
When it recommends rolling back the wrong service, "the model got confused" is not a
root cause. You need, per run:

- one record per **model call**: step, latency, input/output tokens, finish reason;
- one record per **tool call**: tool, call ID, latency, success or the error;
- one **end** record: why the run stopped.

JSON Lines is the simplest durable form (one object per line, written atomically under
a lock so concurrent tools don't interleave). In production the same structure becomes
OpenTelemetry spans ([12/l03](../../12-observability/l03-logs-and-traces/)): the
GenAI semantic conventions name them `invoke_agent {agent}`, `chat {model}` and
`execute_tool {tool}`, with token counts as attributes on the chat span. Log metadata
always; log message *content* only when enabled, truncated and redacted (l04), because
prompts and tool results contain whatever your logs and code contain.

Two numbers worth a dashboard: **cost per successful run** (failed runs included in the
cost) and **steps per run** (a rising median means the agent is struggling, before
anyone complains).

### Evals: tests for behaviour that isn't deterministic

Unit tests (this challenge's grader) check your *code* against scripted model replies:
free, deterministic, run on every commit. They can't tell you whether the agent finds
the right root cause, because that depends on a model that samples.

An **eval** runs the real agent on a set of tasks with known answers, many times, and
reports rates:

- **Tasks** come from real incidents: 20-50 to start, each with a check you can
  compute (right service, right severity, cites the right deploy). Keep some held out:
  a prompt tuned while watching task 7 fail will look better on task 7 than on new ones.
- **Grade with code, check by check,** so a change that fixes grouping but breaks
  citations shows up as exactly that. Use a model as judge only for what code can't
  check, and calibrate it against human labels first.
- **A pass rate is a sample.** 8 passes out of 10 is consistent with a true rate
  anywhere from about 50% to 95%. Report a range, compare versions task by task, and
  run the *same* version twice to see how big the noise is before believing a
  difference.
- **pass^k beats pass@k for production.** pass@k: at least one of k runs passed.
  pass^k: all k did. An agent that runs once, unattended, needs the second.
- Separate **unscored** runs (provider outages, harness bugs) from failures, and don't
  silently drop them: long, hard runs are the ones most likely to hit an outage.

## Try it

The starter's test shows the shape of a scripted conversation. After `./setup.sh`:

```bash
cd challenge/work
go test -run TestOneToolThenAnswer -v ./...
```

With the stub it fails with `not implemented`. Once your loop works it passes, and `-v`
prints the trace: two `model` lines, two `tool` lines and an `end` line.

Watch the raw protocol of a tool call against the fake server (from `lib-fakellm/`):

```bash
go run ./cmd/fakellm -script scenarios/tool-call.json &
curl -s localhost:8099/v1/generate -d '{"model":"fake-1","messages":[
  {"role":"user","content":"checkout is failing"}]}' | jq .message
curl -s localhost:8099/v1/generate -d '{"model":"fake-1","messages":[
  {"role":"user","content":"checkout is failing"},
  {"role":"assistant","tool_calls":[{"id":"call_1","name":"list_deploys","arguments":"{\"service\":\"checkout\",\"limit\":3}"}]},
  {"role":"tool","tool_call_id":"call_1","content":"[{\"version\":\"v2.14.0\",\"at\":\"2026-11-18T14:02:00Z\"}]"}]}' | jq .message.content
kill %1
```

The first reply asks for `list_deploys` with `call_1`; the second request carries the
result with that ID and gets the final text. Your loop automates exactly this exchange.

Look at the sample data the way the agent will (from `challenge/work/`):

```bash
jq -c '.checkout.error_rate[12:18][]' data/metrics.json
jq 'sort_by(.at) | reverse | map(select(.service=="checkout"))' data/deploys.json
grep -n 'deploy:\|ERROR' data/logs/checkout.log | head -5
```

The error rate steps from 0.002 to 0.071 at 14:05, three minutes after `v2.14.0` cut the
database pool from 50 to 10, and the first `connection pool exhausted` errors follow.
That is the diagnosis a good run produces, in three or four tool calls.

## Common mistakes

- **Appending tool results before the assistant message that asked for them**, or
  dropping the assistant message. The next request is a 400 about an unanswered or
  unknown tool call.
- **Returning early on the first bad call** in a reply, leaving the others unanswered.
- **Running every call in a reply concurrently.** Works in every test that only reads;
  breaks the first time a reply mixes a change and a check.
- **Collecting results in completion order.** The model can cope, but replays, tests
  and prompt caching can't.
- **Letting a tool panic kill the run.** One bad input from the model takes down the
  agent; recover per call and report it as a result.
- **Unbounded results.** One `read_log` of a 50 MB file is a 400 for exceeding the
  context window, or a very expensive run.
- **A trace written with `fmt.Fprintf` from several goroutines.** Lines interleave and
  the JSONL no longer parses. Marshal the whole line, write it under a mutex.
- **Judging a prompt change from one run.** The same agent can take 6 steps on one run
  and 20 on the next. That variance is the baseline any improvement must beat.

## Check yourself

1. A request to triage "is checkout healthy?" needs the deploy list, the error rate and
   the p99 for one service. Workflow or agent? What about "why did checkout page
   tonight?"
2. A reply contains `[read_log, query_metrics, propose_rollback, list_deploys]`, all
   allowed. In what stages does your loop run them, and why does order matter even
   though only one has side effects?
3. The model calls `read_log` with `{"service": "checkout", "max_lines": 500}`. What does
   it get back, and what does the next turn probably look like?
4. Your agent hits `MaxSteps` on 15% of runs, always cycling between `list_deploys` and
   `read_log`. Name three things to look at before raising the limit.
5. Two prompt versions score 17/20 and 19/20 on the eval set. Has the second one
   improved the agent?
6. Why is the trace's `latency_ms` for a tool measured around the tool's own run, and
   what would you see if it included the wait for a concurrency slot?

<details>
<summary>Answers</summary>

1. The first is a workflow: the three reads are known in advance, so run them (in
   parallel) and have the model summarise. The second is an agent: what to read next
   depends on what the deploy list and metrics show.
2. `[read_log, query_metrics]` together (up to `Parallelism`), then `propose_rollback`
   alone, then `list_deploys`. The proposal (and its human approval) should be based on
   what the model asked to see before it, and nothing after it in the reply may run
   until it is decided; in general a barrier preserves "this, then that" intent the
   model expressed by ordering the calls.
3. An error result naming `$.max_lines` and its maximum of 200, and the tool does not
   run. The model typically retries with `max_lines: 200` and pages with `start_line`.
4. The tool results (does `read_log` say how to page, or does the agent re-read the same
   range?), the error messages it gets (does one say "retrying won't help"?), the
   system prompt (does it say when to stop?), and whether a needed tool is missing
   entirely. Raising the limit only makes the loops more expensive.
5. Not shown. Two passes out of twenty is well inside run-to-run noise. Run each
   version several times per task, compare task by task, and run the same version
   twice to measure the noise first.
6. To show where time goes in the *tool*. Including the semaphore wait would make
   fast tools look slow when the stage is crowded, hiding whether the tool or the
   concurrency limit is the bottleneck. Trace the wait separately if you need it.

</details>

## Further reading

- *Building AI Agents in Go* (Dayna Blackwell): ch. 1 (the agentic loop and its four
  stages, chatbot vs workflow vs agent, turn limits, tool failures as messages), ch. 4
  (tool definitions, the pairing invariant, results vs errors, error wording drives
  behaviour), ch. 5 (stop reasons, cost budgets, partial results, validating replies),
  ch. 7 (designing tools: narrow, prefixed, terse results, a final-answer tool, safety
  flags), ch. 8 (context policies: trimming, clearing, compaction, prompt caching), ch. 9
  (parallel tool calls with read-only stages and barriers, bounded concurrency), ch. 12
  (logs, traces and the GenAI span names, cost per fixed task), ch. 13 (evals: tiers,
  confidence ranges, pass@k and pass^k, graders, unscored runs).
- *Practical Agentic Coding* (Abhijeet Patil and Manisha Patil): ch. 2 (memory types
  and context management tactics), ch. 9 (agent memory and context models), ch. 15
  (measuring agentic systems: leading vs lagging signals).
- [OpenTelemetry semantic conventions for generative AI](https://opentelemetry.io/docs/specs/semconv/gen-ai/)
  (span names and attributes for model and tool calls).
- Go: [sync.WaitGroup.Go](https://pkg.go.dev/sync#WaitGroup.Go),
  [context](https://pkg.go.dev/context), [encoding/json](https://pkg.go.dev/encoding/json).
