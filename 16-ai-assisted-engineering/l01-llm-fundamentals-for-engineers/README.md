# l01 LLM fundamentals for engineers: tokens, sampling, tool calls and failure modes

By the end you can explain what actually happens in one call to a hosted LLM API, estimate
what it costs and how long it takes, say why the same prompt gives different answers,
read and write the JSON of a tool-calling conversation, parse a streamed reply, and write
a client that handles every way a model call fails: rate limits, overload, hangs,
truncation, refusals and output that doesn't match the schema you asked for.

## Why it matters on a platform team

A platform team that builds AI developer tooling for a few hundred services ends up
owning the **client** every tool uses: the review bot, the incident summariser, the
triage agent, the CI gate. That client decides how long a pipeline waits, whether a
throttled account recovers or stays throttled, what a malformed reply turns into, and
how much the company spends. None of that is about prompts. It is ordinary distributed-
systems engineering against a dependency that is slow, expensive, rate-limited and,
unlike most dependencies, **non-deterministic**. This lesson is the mechanics; l02-l04
build agents and guardrails on top of them.

## Concepts

### What one model call is

A hosted model is a remote function from text to text. It can't read your files, run a
command or remember you: everything it knows about your task arrives in the request, and
everything it "does" is text your program chooses to act on.

The request is a list of **messages**, each with a **role**:

- `system`: standing instructions from the application ("You triage incidents. Be
  terse.").
- `user`: the person's (or your program's) input.
- `assistant`: what the model said earlier.
- `tool`: the result of a tool the model asked for (below).

The API is **stateless**. To continue a conversation you send the whole history again,
every turn. Your program, not the provider, holds the conversation; that program is
usually called the **harness**. Owning the history is a feature: you decide exactly
what the model sees (and what it doesn't, such as a secret in a log; see l04).

The generic shape used throughout this module:

```json
{
  "model": "fake-1",
  "messages": [
    {"role": "system", "content": "You triage incidents for the platform team."},
    {"role": "user", "content": "checkout 5xx rate is 7% since 14:05. Why?"}
  ],
  "temperature": 0,
  "max_tokens": 512
}
```

and the reply:

```json
{
  "id": "gen-41",
  "model": "fake-1",
  "message": {"role": "assistant", "content": "The spike starts 3 minutes after ..."},
  "finish_reason": "stop",
  "usage": {"input_tokens": 61, "output_tokens": 48}
}
```

Real vendors' APIs differ in field names and nesting, but every one of them has these
parts. Keep the vendor's **wire types** in one package and convert them to your own
types at the boundary, so the rest of your code never depends on one vendor's quirks.

### Tokens

Models read and write **tokens**, not characters or words. A tokenizer splits text into
pieces from a fixed vocabulary, built by **byte-pair encoding**: start from single bytes
(so any input can be encoded), then repeatedly merge the most common adjacent pair into
a new vocabulary entry. Common English words become one token, often with their leading
space; rare identifiers, log lines, UUIDs, base64 and non-English text break into many
small pieces.

Useful rules of thumb:

- English prose: about 4 bytes per token. Code, JSON, stack traces and log lines: often
  2-3 bytes per token, so they cost more per line than prose.
- Every model family has its **own** tokenizer, so the same text is a different number
  of tokens (and a different price) on different models. Compare cost per *task*, not
  price per token.
- The only exact count is the one the API bills you: `usage.input_tokens` and
  `usage.output_tokens` in each reply. Estimates are for deciding *before* sending (l02
  uses one to keep requests under a budget); calibrate them from real usage.

### Context windows, and why "fits" isn't the goal

The **context window** is the most tokens one call can hold: the input plus the reply.
It is a hard limit: go over it and the API refuses the request, or some gateways
silently drop messages from the middle.

The window is the wrong number to plan around, for three reasons:

1. **Cost.** You pay for every input token on every call. A conversation of *n* turns
   resends turn 1 *n* times, so the cost of a whole conversation grows roughly with the
   square of its length.
2. **Quality.** Accuracy drops long before the window is full. Facts buried in the
   middle of a long prompt are used less reliably than facts near the start or end
   ("lost in the middle"). Attention is a weighted blend whose weights sum to one, so
   every irrelevant token you add dilutes the ones that matter.
3. **Latency.** Processing input takes time; a huge prompt delays the first output
   token.

**Prompt caching** softens the cost: providers can reuse work on an identical *prefix*
of a request they saw recently and bill it at a fraction of the input price. It rewards
a stable prefix (system prompt and tool definitions first, never a timestamp at the
top) and breaks from the first byte that differs.

Treat context as a budget. l02 trims and summarises it.

### Sampling, temperature and the limits of determinism

A model doesn't produce an answer; it produces a **probability distribution** over the
next token. Generation is a loop: pick a token, append it, predict again, until an
end-of-reply token or the `max_tokens` limit.

- **Greedy decoding** always picks the most likely token. Repeatable on one machine, but
  prone to loops and bland text.
- **Sampling** picks at random in proportion to the probabilities. That, not a changing
  model, is the main reason the same prompt gives different answers.
- **Temperature** reshapes the distribution before sampling. Below 1 it sharpens it
  (towards greedy at 0); above 1 it flattens it, giving rare tokens more chances.
  **Top-p** keeps only the most likely tokens whose probabilities add up to *p*.

Temperature 0 is **not** a determinism guarantee. Batching with other users' requests,
different hardware, floating-point order and provider-side model updates flip
near-ties, and one different early token sends the rest of the reply down another
path. Consequences for engineering:

- **Test outcomes, not wording.** Assert that the JSON validates, that the right tool
  was called, that the file compiles; never compare a reply string.
- Unit tests run against a **scripted fake** (this module's `lib-fakellm`), never a live
  model: free, instant, and the same every time. Measuring how well the real model does
  the job is a different activity, **evals**, run many times and reported as a rate
  (l02).
- Pin a **dated model version** in production. "Latest" changes under you.

### Hallucination is the mechanism working

The model produces *likely* text. Nothing in it checks whether the text is true, so a
fluent, confident, wrong answer (a flag that doesn't exist, a function that was never
written, a cause the logs don't support) is the normal failure, not a rare one. The
defence is structural: make claims checkable (structured output, file:line references)
and check them with code (does the flag exist, does the test fail before the fix and
pass after). Never pipe model output straight into something that acts.

### Structured output and JSON Schema

Programs need fields, not prose. You ask for structured output by sending a **JSON
Schema** with the request (`response_format` here). Providers enforce it with varying
strength:

- **Instruction only:** the schema is pasted into the prompt. The model usually
  complies, sometimes wraps the JSON in a Markdown code fence with "Sure! Here it is:"
  in front, sometimes invents a field or an enum value.
- **Constrained decoding:** the provider only lets the model pick tokens that keep the
  output valid against the schema. Much stronger for *shape*, but often supports only
  part of JSON Schema, and still says nothing about *meaning* (`"service": "checkout"`
  can be valid and wrong).

Either way, **validate on your side**. A small validator for the keywords you use
(`type`, `required`, `enum`, `additionalProperties: false`, `items`, bounds) catches
almost everything. When validation fails, a **repair loop** sends the bad reply back
with the exact problems ("`$.severity`: value is not one of sev1..sev4") and asks again.
Bound it: one or two repairs fix most slips; if they don't, the prompt or schema is
wrong, and more calls only spend money. Truncated replies are not repaired; raise
`max_tokens` instead.

### Tool calling: the protocol

A model can't run anything, but it can **ask** your program to. You describe tools in
the request: a name, a description written for a reader who can't see your code, and a
JSON Schema for the arguments.

```json
"tools": [{
  "name": "list_deploys",
  "description": "Recent production deploys of one service, newest first.",
  "parameters": {"type": "object",
                 "properties": {"service": {"type": "string"}, "limit": {"type": "integer"}},
                 "required": ["service"], "additionalProperties": false}
}]
```

When the model wants a tool, its reply has `tool_calls` (and `finish_reason`
`tool_calls`). Your program runs each one and sends back one `tool` message per call,
carrying the call's `id`:

```json
{"role": "assistant", "content": "Checking deploys.",
 "tool_calls": [{"id": "call_1", "name": "list_deploys",
                 "arguments": "{\"service\": \"checkout\", \"limit\": 3}"}]},
{"role": "tool", "tool_call_id": "call_1",
 "content": "[{\"version\": \"v2.14.0\", \"at\": \"14:02Z\"}]"}
```

Rules that trip people up:

- `arguments` is a **string containing JSON**, written by the model. It can be invalid
  JSON, miss a required field, or name a tool you never offered. Validate before
  running anything.
- **Pairing:** every tool call gets exactly one tool message with its ID, before the
  next assistant message. Break it and the next request is rejected with a 400 that
  points nowhere near the real bug. (The fake model enforces this too.)
- One reply can hold **several** calls, plus text. The order can matter (edit, then
  test).
- A tool that fails returns a tool message flagged as an error with a reason the model
  can act on. It doesn't crash the program. l02 is about this loop.

### Streaming

Without streaming, a reply arrives all at once after several seconds of silence. With
`"stream": true` the server sends it as it is generated, using **server-sent events**
(SSE): a `text/event-stream` body made of lines.

```
: keep-alive

data: {"delta":{"content":"The spike"}}

data: {"delta":{"content":" starts at"}}

data: {"finish_reason":"stop"}

data: {"usage":{"input_tokens":61,"output_tokens":48}}

data: [DONE]
```

- An event is the lines up to a blank line. `data:` lines carry the payload (several
  are joined with a newline); lines starting with `:` are comments that keep idle
  proxies from closing the connection.
- Each payload is a **delta**: a piece of the reply. Text pieces don't respect word or
  even character boundaries in general (the fake splits on characters). Tool calls
  arrive in pieces matched by an **index**: the first carries the ID and name, the rest
  carry fragments of the arguments, which are only valid JSON once complete.
- The finish reason and the usage arrive in **separate** events, usage last. Stop
  reading at the finish reason and you lose the bill.
- Streaming improves **time to first token**, not total time. It matters to a human
  watching; a batch job doesn't care.
- A stream can break halfway. A reply without a finish reason is **incomplete**: never
  hand half an answer on as the whole thing, and never put it in the conversation
  history. A broken stream can't be resumed; retrying means starting the whole call
  again, after telling whoever was displaying the partial text to discard it.

### Cost and latency

| Driver | Effect |
|---|---|
| Input tokens | Billed on every call; in a conversation, the same history is billed again each turn. Cached prefixes are cheaper. |
| Output tokens | Several times the input price, and **slow**: generated one token at a time, so latency grows with reply length. |
| Reasoning tokens | Some models "think" in hidden output tokens before answering. Billed as output, invisible in the reply, and they can make a trivial-looking call expensive and slow. |
| Model size | Bigger models cost more per token and are slower; a small model is often good enough for routing, extraction or summarising. |
| Retries | Every retried attempt that reached the model may be billed. |

Latency ≈ queueing + time to process the input + (output tokens ÷ generation speed).
Seconds to tens of seconds is normal; a reasoning model can take over a minute. So
timeouts for model calls are minutes, not the 2-second budgets of internal RPCs, and
they belong on the **context** per attempt, not on a shared `http.Client`.

### How model calls fail, and what the client does

| Failure | Looks like | Client response |
|---|---|---|
| Rate limit | 429, often `Retry-After` | wait at least `Retry-After`; give up if it is longer than you can afford |
| Overload / provider error | 500, 502, 503, 504 | retry with backoff and jitter |
| Error inside a success | 200 whose body is an error object (a gateway accepted, the upstream model failed) | treat as a 502 |
| Garbage body | 200 with HTML or truncated JSON | retry; report a bad response if it persists |
| Hang | no answer | per-attempt deadline, then retry |
| Bad request, bad key, no credit | 400, 401, 402, 403 | never retry: the same request fails the same way |
| Truncation | `finish_reason: length` | return the partial reply *and* an error; never treat it as the answer |
| Refusal / filter | `finish_reason: refusal` or `content_filter` | return it as an error the caller can see; retrying costs money for the same answer |
| Schema violation | valid JSON, wrong shape | bounded repair loop |
| Hallucinated tool or arguments | unknown tool name, bad arguments | an error **result** sent back to the model (l02) |

This builds directly on [03/l07](../../03-go-devops-tooling/l07-designing-for-failure/):
exponential backoff with jitter, which errors are retryable, and contexts for every
wait. Two things are specific to model APIs:

- **Retries nest.** Vendor SDKs often retry twice by default. Wrap one in your own
  three-attempt loop inside an agent that retries failed turns, and one outage becomes
  dozens of billed requests. Have exactly one layer that retries, and make the error it
  returns after giving up say so.
- **A very long `Retry-After` is information**, not an instruction to sleep. A client
  that silently waits an hour holds a CI runner for an hour. Cap it, return the error,
  and let the caller decide.

## Try it

The fake model doubles as a local server, so you can see real bytes on the wire. From
this module's `lib-fakellm/` directory:

```bash
go run ./cmd/fakellm -script scenarios/hello.json &
curl -s localhost:8099/v1/generate \
  -d '{"model":"fake-1","messages":[{"role":"user","content":"hi"}]}' | jq .
```

Expect a reply with `finish_reason: "stop"` and an estimated `usage`. Send it again: the
script has one step, so you get a 500 `script_exhausted`. Stop the server (`kill %1`).

A flaky afternoon, by hand:

```bash
go run ./cmd/fakellm -script scenarios/flaky.json &
for i in 1 2 3; do
  curl -s -o /dev/null -D - localhost:8099/v1/generate \
    -d '{"model":"fake-1","messages":[{"role":"user","content":"hi"}]}' | head -3
done
kill %1
```

The first response is `429` with `Retry-After: 2`, the second `503`, the third `200`.
Your client in the challenge has to turn that sequence into one successful call,
without hammering the server.

A stream, and a broken one:

```bash
go run ./cmd/fakellm -script scenarios/hello.json -loop &
curl -sN localhost:8099/v1/generate \
  -d '{"model":"fake-1","stream":true,"messages":[{"role":"user","content":"hi"}]}'
kill %1
go run ./cmd/fakellm -script scenarios/broken-stream.json &
curl -sN localhost:8099/v1/generate \
  -d '{"model":"fake-1","stream":true,"messages":[{"role":"user","content":"hi"}]}'; echo "curl exit: $?"
kill %1
```

The first prints a keep-alive comment, small `data:` events, the finish reason, usage
and `[DONE]`. The second stops mid-word and curl exits non-zero (18, partial transfer):
there is no finish reason, so the reply is incomplete.

The tool-calling protocol, including the pairing rule:

```bash
go run ./cmd/fakellm -script scenarios/tool-call.json &
curl -s localhost:8099/v1/generate -d '{"model":"fake-1","messages":[
  {"role":"user","content":"why is checkout failing?"},
  {"role":"assistant","tool_calls":[{"id":"call_1","name":"list_deploys","arguments":"{}"}]},
  {"role":"user","content":"well?"}]}' | jq .
kill %1
```

The fake answers `400 invalid_request` naming `call_1`: a tool call without a tool
result. Fix the request by putting a `{"role":"tool","tool_call_id":"call_1",
"content":"[]"}` message in place of the second user message and it is accepted.

Finally, `scenarios/structured.json` shows the most common structured-output slip: the
JSON is fenced in Markdown with chatter around it, and `severity` is `"high"` instead of
one of `sev1`-`sev4`. Validate it by eye against the schema in the challenge README, then
write the repair message you would send.

## Common mistakes

- **Timeout on the shared `http.Client`.** `http.Client{Timeout: 30 * time.Second}`
  kills legitimate long replies and says nothing about whose limit fired. Put a deadline
  on each attempt's context, with a cause (`context.WithTimeoutCause`).
- **Retrying everything.** A 400 or 401 retried three times is three identical failures
  and a slower error. A refusal retried is the same refusal, billed again.
- **Retrying without jitter.** Every client that was throttled together comes back
  together and is throttled again: retries arrive in synchronised waves.
- **Sleeping with `time.Sleep`.** It ignores cancellation; a cancelled CI job keeps a
  goroutine asleep for the full `Retry-After`. Use a timer and `select` on
  `ctx.Done()`.
- **Trusting the finish reason to detect tool calls.** Some compatible servers say
  `stop` on a reply that contains tool calls. Look at the message.
- **Treating a `length` reply as the answer.** The JSON is cut off mid-field, or the
  summary stops before the conclusion. Symptom: `unexpected end of JSON input` three
  calls later.
- **Parsing SSE with `strings.Split(body, "\n\n")` after reading the whole body.** That
  isn't streaming, and a `data:` payload split across two lines, a `\r\n`, or a
  comment line breaks it.
- **Unbounded repair loops.** A schema the model can't satisfy (an enum value that
  isn't in the prompt's vocabulary) loops until the budget is gone.
- **Comparing reply strings in tests.** Flaky the first time the provider updates the
  model. Compare decisions and structure.

## AWS ↔ GCP

Both clouds sell access to hosted models through a managed AI service inside your own
account, instead of calling a model vendor directly over the internet. What matters to a
platform team is the same on both:

| Concern | AWS | GCP |
|---|---|---|
| Who may call which model | IAM policies on the model resources; SCPs to restrict which models an organisation may use | IAM roles on the project; an organisation policy constraint listing allowed models |
| Keeping traffic private | VPC interface endpoints (PrivateLink) | Private Service Connect |
| Credentials for workloads | IAM roles (IRSA / EKS Pod Identity), no static keys | Workload Identity Federation for GKE, no static keys |
| Quotas and 429s | per-account, per-region, per-model token and request quotas | per-project, per-region quotas |
| Data residency | pick the region; check where inference actually runs | same |

The client in this lesson works unchanged behind either: the wire format differs, the
failure handling doesn't.

## Check yourself

1. A request has a 2,000-token system prompt and grows by 500 tokens a turn. Roughly how
   many input tokens does a 10-turn conversation bill in total, and what would prompt
   caching change?
2. You set temperature to 0 and the nightly test that compares the model's summary to a
   saved string still fails one night in ten. Why, and what should the test assert
   instead?
3. A call returns `429` with `Retry-After: 900`. Your client's `MaxRetryAfter` is 60 s.
   What does it do, and why is that better than waiting?
4. A stream delivers 40 text deltas, then the connection drops. No finish reason
   arrived. What does the client return, and what must not happen to those 40 pieces?
5. Structured output with constrained decoding is on. Why validate anyway, and why is a
   repair loop bounded?
6. The model's reply asks for two tool calls. Your program runs the first, the second
   panics, and you send the next request with one tool message. What does the API say,
   and what should the program have sent?

<details>
<summary>Answers</summary>

1. Turn *k* sends 2,000 + 500*k* tokens, so ten turns send 20,000 + 500 × 55 = 47,500
   input tokens. With caching, each request's prefix (everything up to the previous
   turn) is billed at the cached rate, so you pay full price for roughly the new 500
   tokens a turn plus the cached rate for the rest: the total drops severalfold.
2. Temperature 0 isn't deterministic: batching, hardware and provider updates flip
   near-ties, and one different token changes the rest of the text. Assert on outcomes:
   the summary validates against a schema, names the right service, cites the right
   deploy. And run the model-quality check as an eval with a pass *rate*, not as a unit
   test.
3. It stops retrying and returns the 429 as an `*APIError` with `RetryAfter` set to 15
   minutes. The caller knows its own deadline: a CI step should fail fast with a clear
   message, a batch job might reschedule itself. Sleeping holds resources and hides the
   problem.
4. An incomplete-stream error. The partial text must not be treated as the answer, must
   not go into the conversation history, and any display that showed it should be told
   to discard it. Retrying means a whole new call.
5. Constrained decoding guarantees shape (and often only part of JSON Schema), not
   meaning, and not every provider or model supports it the same way. The repair loop
   is bounded because if two repairs didn't fix it, the problem is the prompt or the
   schema, and each further call is billed.
6. A 400: a tool call has no result. Every call gets exactly one tool message; the one
   that panicked gets a tool message flagged as an error ("tool crashed: ..."), and the
   run continues.

</details>

## Further reading

- *Building AI Agents in Go* (Dayna Blackwell): ch. 1 (what a model call is, the
  harness, stateless conversations), ch. 2 (a hand-written client, per-call deadlines on
  the context, reading replies, usage and finish reasons), ch. 3 (tokens, byte-pair
  encoding, sampling and temperature, why temperature 0 still varies, attention and
  context rot, prompt caching), ch. 4 (tool definitions and the tool-calling wire
  format), ch. 5 (classifying API failures, bad replies, testing rare failures
  offline), ch. 6 (streaming and server-sent events, assembling deltas, incomplete
  streams), ch. 12 (retry classification, full-jitter backoff, honouring Retry-After
  with a cap, nested retries).
- *Practical Agentic Coding* (Abhijeet Patil and Manisha Patil): ch. 2 (the context
  window as the constraint behind everything, lost-in-the-middle, memory types).
- [WHATWG HTML: Server-sent events](https://html.spec.whatwg.org/multipage/server-sent-events.html)
  (the event-stream format and its parsing rules).
- [JSON Schema 2020-12 validation vocabulary](https://json-schema.org/draft/2020-12/json-schema-validation).
- [RFC 9110 section 10.2.3: Retry-After](https://www.rfc-editor.org/rfc/rfc9110#section-10.2.3).
- Go: [context](https://pkg.go.dev/context) (`WithTimeoutCause`, `Cause`),
  [net/http](https://pkg.go.dev/net/http), [bufio.Scanner](https://pkg.go.dev/bufio#Scanner).
