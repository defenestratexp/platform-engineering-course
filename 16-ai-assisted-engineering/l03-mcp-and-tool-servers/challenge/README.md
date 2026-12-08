# l03 challenge: a read-only service-catalog MCP server

**Type:** build to a contract. **Time:** 3-4 hours. **Needs:** Go 1.25+. Offline.

Every team's coding agent keeps asking the same questions: *which services does team
X own, what is this service's SLO, how much error budget is left, what does the policy
say about deploying with no budget?* Today each agent answers them by scraping a wiki
page or, worse, guessing. The platform team will publish the answers once, as an MCP
server any agent host can launch, backed by the service catalog. It must be
**read-only by construction**: an agent that can talk to it cannot change anything.

Build the server, speaking the current protocol revision, **2026-07-28**, over stdio.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go build -o catalog-mcp . && ./catalog-mcp -catalog catalog.json -policy slo-policy.md
```

`work/` is a `main` package, `example.com/catalogmcp`, with a sample `catalog.json`
and `slo-policy.md`. Standard library only. Type a request into the running server
(one line), or pipe one in:

```bash
echo '{"jsonrpc":"2.0","id":1,"method":"server/discover","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}' \
  | ./catalog-mcp -catalog catalog.json -policy slo-policy.md
```

## Contract

### Process

- `catalog-mcp -catalog <file> -policy <file>`. If either flag is missing, or either
  file can't be read or parsed, write a message to stderr and exit non-zero.
- Read JSON-RPC messages from stdin, one per line. Write each response to stdout as
  **one line** of JSON. Nothing else ever goes to stdout; logs go to stderr.
- Lines can be long: accept a request line of at least 1 MB.
- When stdin reaches end of file, exit with status 0 (finish or drop in-flight work
  first, your choice; write nothing after the last response).
- Requests may arrive before earlier ones are answered. Every request gets exactly one
  response; responses may come in any order.

### The catalog

```json
{"services": [{"name": "checkout", "team": "commerce", "tier": "tier1",
  "slo":     {"availability": 99.9, "latency_p99_ms": 300, "window_days": 28},
  "current": {"availability": 99.82, "latency_p99_ms": 412}}]}
```

Availability is a percentage. The **error budget remaining** is
`1 - (100 - current.availability) / (100 - slo.availability)`: `1` means untouched, `0`
spent exactly, negative overspent (checkout above: `1 - 0.18/0.1 = -0.8`).

### Messages

Each line is one JSON-RPC 2.0 message. Check, in this order:

| Condition | Response |
|---|---|
| not valid JSON | error `-32700`, `"id": null` |
| valid JSON but not an object (a batch array, a number) | error `-32600`, `"id": null` |
| no `id` member: a **notification** | **no response, ever** (whatever it contains) |
| `jsonrpc` isn't `"2.0"`, `method` isn't a string, or `id` isn't a string or number | error `-32600` (with the `id` if it is a string or number, else `null`) |
| `method` is `initialize` (a legacy client) | an error, code of your choice, whose message or data names the supported version `2026-07-28` |
| `method` is not one of the five below | error `-32601` |
| `params._meta` lacks `io.modelcontextprotocol/protocolVersion` (a string) or `io.modelcontextprotocol/clientCapabilities` (an object) | error `-32602` |
| the protocol version isn't `2026-07-28` | error `-32022`, with `data` `{"supported": ["2026-07-28"], "requested": "<what was sent>"}` |
| otherwise | handle the method |

A response echoes the request's `id` exactly (`7` stays the number 7, `"a"` the string).
An error is `{"jsonrpc": "2.0", "id": ..., "error": {"code": ..., "message": "...",
"data": ...}}` with a non-empty message. A result is `{"jsonrpc": "2.0", "id": ...,
"result": {...}}`, and **every result** has `"resultType": "complete"`; also put
`{"io.modelcontextprotocol/serverInfo": {"name": ..., "version": ...}}` in each result's
`_meta`.

### Methods

**`server/discover`** returns `supportedVersions: ["2026-07-28"]`, `capabilities` with
`tools` and `resources` objects (`{}` is fine), and the `serverInfo` in `_meta`. An
`instructions` string is optional.

**`tools/list`** returns `tools`: exactly these two, the same list in the same order on
every call (no pagination):

| Tool | `inputSchema` | Result |
|---|---|---|
| `list_services` | `team` (string), `tier` (string, `enum` `["tier1", "tier2", "tier3"]`); neither required | `{"services": [{"name", "team", "tier"}, ...]}`: the services matching **every** given filter, sorted by name; `[]` when none match |
| `get_service_slo` | `service` (string, required) | `{"service", "tier", "objectives": {"availability", "latency_p99_ms", "window_days"}, "current": {"availability", "latency_p99_ms"}, "error_budget_remaining"}` (within 0.001) |

Each tool has a `name`, a `description` a model can choose by (a sentence or more), an
`inputSchema` with `"type": "object"` and `"additionalProperties": false`, and
`annotations` with `"readOnlyHint": true` and `"destructiveHint": false`. There are no
other tools: nothing that writes.

**`tools/call`** with `params.name` and `params.arguments` (an object; absent means `{}`):

- `name` missing or not a string, or `arguments` not an object: error `-32602`.
- `name` is not one of the two tools: error `-32602`, message naming the tool.
- Arguments that don't fit the tool's schema (a missing or extra field, a wrong type, a
  tier outside the enum), or a service not in the catalog: **not** a protocol error. A
  result with `"isError": true` whose text names the problem field or value (for an
  unknown service, the name the caller sent).
- Success: `"isError": false`, `structuredContent` as in the table, and `content`
  `[{"type": "text", "text": <structuredContent serialised as JSON>}]`. Error results
  have the same `content` shape with the message as the text.

**`resources/list`** returns `resources`: one entry,
`{"uri": "catalog://policies/slo", "name": "...", "mimeType": "text/markdown"}`
(`title` and `description` optional).

**`resources/read`** with `params.uri`: for `catalog://policies/slo`, `contents`
`[{"uri": "catalog://policies/slo", "mimeType": "text/markdown", "text": <the -policy
file, byte for byte>}]`. Any other uri: error `-32602` (`data: {"uri": ...}` is
recommended). Missing `uri`: `-32602`.

## Done when

```bash
cd ..
./verify.sh       # exit 0 = PASS, about 10 seconds
```

`verify.sh` builds your binary, checks gofmt and vet, then runs a hidden MCP client
(a Go test) that launches it with a catalog and policy of its own and checks: discovery
and `serverInfo`; the tool list (exactly two read-only tools, their schemas, a stable
order); filters, sorting, empty results and the budget arithmetic for four services;
seven kinds of bad tool call, including a 200 KB argument; every protocol error in the
table; legacy `initialize`; resources; malformed lines; notifications that must not be
answered; 25 pipelined requests; startup failures; and exit on stdin EOF.

## Rules

- No AI assistance. The tutorial, the MCP specification (revision 2026-07-28) on
  modelcontextprotocol.io, the JSON-RPC 2.0 specification, and `go doc` are your
  references.
- Before writing code, write in `MY-NOTES.md` what happens, message by message, when a
  host's agent wants `checkout`'s error budget: which side sends what.
- Don't edit `verify.sh` or `starter/`.
