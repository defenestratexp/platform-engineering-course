# l03 Working with data and APIs: JSON, YAML, HTTP clients, retries and pagination

By the end you can read and write JSON and YAML without the classic surprises (including
loading YAML safely), turn untrusted input into validated objects, call an HTTP API with
`httpx` or `requests` using timeouts, connection reuse and auth from the environment, retry
only what is safe to retry with exponential backoff, jitter and `Retry-After`, follow
pagination to the real end, and keep a token out of your logs.

## Why it matters on a platform team

Platform tooling is mostly glue between APIs: the cloud's, the cluster's, the CMDB's, the
incident tool's. Those APIs fail in ordinary ways every day: a `503` during a deploy, a `429`
when ten CronJobs start at the same minute, a page that hangs. A client that has no timeout
hangs your job; one that retries everything turns a blip into an outage (a "retry storm"); one
that stops paging early produces a report that is wrong and looks right. YAML is the other
daily input, and the default way of loading it in old code can run arbitrary code.
[03 l03](../../03-go-devops-tooling/l03-remote-data/) and
[03 l07](../../03-go-devops-tooling/l07-designing-for-failure/) cover the same ground in Go.

## Concepts

### JSON

```python
import json
from pathlib import Path

data = json.loads(Path("inventory.json").read_text(encoding="utf-8"))   # str -> objects
text = json.dumps(data, indent=2, sort_keys=True)                        # objects -> str
with open("out.json", "w", encoding="utf-8") as f:
    json.dump(data, f)                                                   # straight to a file
```

- JSON maps to Python as object → `dict`, array → `list`, string → `str`, number →
  `int`/`float`, `true`/`false` → `True`/`False`, `null` → `None`. Nothing else: a `datetime`,
  `set`, `Path` or `Decimal` makes `dumps` raise `TypeError: Object of type datetime is not
  JSON serializable`. Convert explicitly (`dt.isoformat()`), or pass `default=str` when you
  only need *some* string.
- A decoding error is `json.JSONDecodeError`, a subclass of `ValueError`, with the line and
  column. Catch it where you can say which file was bad.
- `sort_keys=True` makes output stable, which matters for diffs, golden-file tests and
  "did anything change?" checks.
- For huge inputs, JSON Lines (one object per line) lets you stream with a plain `for line in
  f`. The standard `json` module reads whole documents only.

### YAML, and loading it safely

YAML is a superset of JSON with comments, anchors and **tags**. PyYAML (`import yaml`) is the
usual library. The loader you pick decides what tags may do:

| Call | What it builds | Use it for |
|---|---|---|
| `yaml.safe_load(text)` | only plain data: dicts, lists, strings, numbers, booleans, `None`, dates | anything you didn't write yourself: config files, API payloads, manifests |
| `yaml.safe_load_all(text)` | the same, for multi-document streams (`---` separated) | Kubernetes manifests |
| `yaml.load(text, Loader=yaml.Loader)`, `yaml.unsafe_load(text)` | arbitrary Python objects: `!!python/object/apply:os.system ["..."]` **calls** `os.system` | never on untrusted input |

`yaml.load` without a `Loader` argument is an error in PyYAML 6, precisely so nobody gets
the unsafe one by accident; old code and blog posts that pass `Loader=yaml.Loader` re-open the
hole. With `safe_load`, a Python tag raises `yaml.constructor.ConstructorError` (a
`yaml.YAMLError`), which you report as an invalid file.

PyYAML implements YAML **1.1**, whose implicit typing surprises people:

```python
>>> yaml.safe_load("country: no\nmode: 0755\nversion: 1.10\nwindow: 12:30\nenabled: on")
{'country': False, 'mode': 493, 'version': 1.1, 'window': 750, 'enabled': True}
```

Norway's country code becomes `False`, a file mode becomes decimal 493 (octal 0755), a
version loses its trailing zero, and a time becomes a base-60 number. Quote values that must
stay strings (`"no"`, `"1.10"`). For writing, `yaml.safe_dump(data, sort_keys=False)` keeps
your key order. The `ruamel.yaml` library implements YAML 1.2 and keeps comments when it
rewrites a file, which matters for tools that edit human-maintained YAML.

### Validate at the edge

Whatever the format, the parser gives you `Any`. Check it once, where it enters the program,
and turn it into something typed:

```python
from dataclasses import dataclass


@dataclass(frozen=True)
class Policy:
    required_labels: list[str]
    allowed_zones: list[str] | None


def parse_policy(raw: object) -> Policy:
    if raw is None:
        raw = {}
    if not isinstance(raw, dict):
        raise ValueError("policy must be a mapping")
    unknown = set(raw) - {"required_labels", "allowed_zones"}
    if unknown:
        raise ValueError(f"unknown keys: {sorted(unknown)}")
    labels = raw.get("required_labels", [])
    if not isinstance(labels, list) or not all(isinstance(x, str) for x in labels):
        raise ValueError("required_labels must be a list of strings")
    zones = raw.get("allowed_zones")
    if zones is not None and (not isinstance(zones, list) or not all(isinstance(x, str) for x in zones)):
        raise ValueError("allowed_zones must be a list of strings")
    return Policy(labels, zones)
```

Rejecting **unknown keys** catches typos (`required_lables:` would otherwise silently require
nothing). For bigger schemas, `pydantic` or `jsonschema` do the same job with less code; the
principle is identical.

### HTTP clients: `requests` and `httpx`

`requests` is the long-standing default; `httpx` has an almost identical API and adds an async
client and HTTP/2. The differences that bite in ops code:

| | `requests` | `httpx` |
|---|---|---|
| Default timeout | **none**: a stalled server hangs you forever | 5 seconds |
| Connection reuse | `requests.Session()` | `httpx.Client()` |
| Redirects | followed by default | **not** followed unless `follow_redirects=True` |
| Async | no | `httpx.AsyncClient` |
| Built-in retries | via `HTTPAdapter(max_retries=urllib3.Retry(...))` | only for connection failures (`HTTPTransport(retries=n)`); status retries are yours |

The shape of a well-behaved client:

```python
import os

import httpx

token = os.environ["INVENTORY_TOKEN"]          # from the environment, never a flag
with httpx.Client(
    base_url="https://inventory.example.com",
    headers={"Authorization": f"Bearer {token}", "User-Agent": "invreport/1.4"},
    timeout=httpx.Timeout(10.0, connect=3.0),  # every request, every phase
) as client:
    resp = client.get("/v1/instances", params={"page_size": 50})
    resp.raise_for_status()                    # 4xx/5xx -> httpx.HTTPStatusError
    page = resp.json()
```

- **One client, many requests.** The client keeps a connection pool, so the TCP and TLS
  handshakes happen once rather than per request. The `with` block closes the pool.
- **`params=`** builds and escapes the query string; never format user values into the URL
  yourself.
- **Timeouts are per phase**: connect, read (time between bytes), write, and pool (waiting for
  a free connection). A server that dribbles one byte every few seconds can defeat a read
  timeout; if you need a hard cap on a whole request, wrap the call in your own deadline.
- **Exceptions**: `httpx.TimeoutException` and `httpx.ConnectError` are both
  `httpx.TransportError`: the request never got a complete answer. `httpx.HTTPStatusError`
  comes from `raise_for_status()`: there *was* an answer and it was an error.
- **Secrets**: don't log request headers or the client's configuration, and be careful with
  exception messages that include URLs (tokens in query strings end up in logs this way). The
  `httpx` logger logs each request line at `INFO`; turn it down to `WARNING` if your URLs carry
  anything sensitive.

### Retries: what, how often, how far apart

Retrying is only safe when repeating the request can't do harm and might succeed:

- **Retry**: connection errors and timeouts; `429 Too Many Requests`; `502`, `503`, `504`
  (and usually `500`). These are about the server's state right now.
- **Don't retry**: `400`, `401`, `403`, `404`, `409`, `422`. The same request will get the same
  answer; retrying just hides the bug for longer.
- **Method matters**: `GET`, `PUT` and `DELETE` are idempotent by definition; a `POST` that
  timed out may have been applied. Retry a `POST` only if the API supports an idempotency key
  (a header with a client-chosen ID the server uses to recognise a repeat).

**Exponential backoff with jitter** spaces the attempts out: wait `base × 2^(n-1)` before
retry *n*, plus a random amount so that a hundred clients that failed together don't retry
together. **Cap the attempts** (and the total time), or one bad page turns a five-minute job
into a five-hour one. **`Retry-After`** on a `429` or `503` is the server telling you how long
to wait (in seconds, or as an HTTP date); waiting less just earns another `429`.

```python
import random
import time

RETRYABLE = {429, 500, 502, 503, 504}


def get_with_retries(client: httpx.Client, url: str, params: dict, attempts: int = 5) -> httpx.Response:
    for n in range(1, attempts + 1):
        try:
            resp = client.get(url, params=params)
            if resp.status_code not in RETRYABLE:
                resp.raise_for_status()        # 4xx: fail now
                return resp
            reason = f"HTTP {resp.status_code}"
            wait = float(resp.headers.get("Retry-After", 0) or 0)
        except httpx.TransportError as e:
            reason, wait = type(e).__name__, 0.0
        if n == attempts:
            raise RuntimeError(f"{url}: giving up after {attempts} attempts ({reason})")
        backoff = 0.5 * 2 ** (n - 1)
        time.sleep(max(wait, backoff) + random.uniform(0, backoff / 10))
    raise AssertionError("unreachable")
```

(`float()` on an HTTP-date `Retry-After` would raise; production code should handle both
forms with `email.utils.parsedate_to_datetime`.) Libraries such as `tenacity` package this
pattern as a decorator. Whatever you use, make sure you know exactly which exceptions and
statuses it retries.

### Pagination

APIs return large collections in pages. The common styles:

- **Token (cursor)**: each answer carries `next_page_token` (GCP), `NextToken` (AWS),
  `continue` (Kubernetes); you send it back to get the next page. The **only** end signal is a
  missing or empty token.
- **`Link` header**: `Link: <https://api.example.com/items?page=3>; rel="next"` (GitHub);
  `httpx` parses it into `resp.links`.
- **Offset/limit**: simple, but items shift between pages if the collection changes during the
  walk.

The classic bug is stopping when a page has fewer items than you asked for. Servers return
short pages all the time (after server-side filtering, at shard boundaries, under load), so a
short page is not the last page unless the token says so. A generator keeps the paging out of
the caller's way:

```python
from collections.abc import Iterator


def instances(client: httpx.Client) -> Iterator[dict]:
    token = None
    while True:
        params = {"page_size": 100} | ({"page_token": token} if token else {})
        page = get_with_retries(client, "/v1/instances", params).json()
        yield from page["items"]
        token = page.get("next_page_token")
        if not token:
            return
```

### Rate limits and concurrency

A tool that fans out (one call per project, per cluster) needs a **concurrency limit** so it
doesn't trip the API's rate limit, and backs off when it does anyway:

```python
from concurrent.futures import ThreadPoolExecutor

with httpx.Client(base_url=API, headers=HEADERS, timeout=10) as client:
    with ThreadPoolExecutor(max_workers=8) as pool:              # at most 8 in flight
        results = list(pool.map(lambda p: fetch_project(client, p), projects))
```

Threads are fine for I/O-bound work like this: the GIL is released while a thread waits on
the network. `httpx.AsyncClient` with `asyncio.gather` and an `asyncio.Semaphore(8)` does the
same in one thread and scales to thousands of concurrent requests; it's worth it when you have
that many, not for eight. `httpx.Client` is safe to share between threads.

## Try it

Run the [challenge](challenge/)'s `./setup.sh` first: it creates `.venv/` with the pinned
`httpx` and `PyYAML`, and starts a fake inventory API on `127.0.0.1:18320`. From the
`challenge/` directory:

```bash
TOKEN=$(cat .run/token)
curl -s -H "Authorization: Bearer $TOKEN" 'http://127.0.0.1:18320/v1/instances?page_size=2' | python3 -m json.tool
curl -s -o /dev/null -w '%{http_code}\n' 'http://127.0.0.1:18320/v1/instances'
```

The first prints two instances and a `next_page_token`; the second prints `401` (no token).
Now page through with `httpx`:

```bash
INVENTORY_TOKEN=$TOKEN .venv/bin/python - <<'EOF'
import os
import httpx

with httpx.Client(base_url="http://127.0.0.1:18320", timeout=2,
                  headers={"Authorization": f"Bearer {os.environ['INVENTORY_TOKEN']}"}) as c:
    c.post("/_admin/scenario/clean")
    token, sizes = None, []
    while True:
        params = {"page_size": 10} | ({"page_token": token} if token else {})
        page = c.get("/v1/instances", params=params).raise_for_status().json()
        sizes.append(len(page["items"]))
        token = page.get("next_page_token")
        if not token:
            break
    print("page sizes:", sizes, "total:", sum(sizes))
    c.post("/_admin/scenario/default")
EOF
```

You'll see `page sizes: [10, 10, 7, 10, 10] total: 47`: the third page is short and isn't
the last. And the YAML trap:

```bash
.venv/bin/python -c '
import yaml
doc = "x: !!python/object/apply:os.getcwd []"
print("unsafe:", yaml.unsafe_load(doc))
try:
    yaml.safe_load(doc)
except yaml.YAMLError as e:
    print("safe_load refused:", type(e).__name__)
'
```

`unsafe_load` *called* `os.getcwd()` and put the result in your data; `safe_load` raised
`ConstructorError`. Run `./teardown.sh` when you're done with the challenge.

## Common mistakes

- **No timeout** (`requests.get(url)`): the job hangs on the first stalled connection.
- **Stopping on a short page**: the report silently misses everything after it.
- **Retrying 4xx**: a `401` retried with backoff takes a minute to tell you the token is wrong.
- **Retrying without a cap or without backoff**: a retry storm that keeps the outage going.
- **Ignoring `Retry-After`**: every retry earns another `429`.
- **Swallowing the failure and writing a partial result** (`except Exception: items = []`):
  zero violations, exit 0, everyone happy and wrong.
- **`yaml.load(f, Loader=yaml.Loader)`** on a file anyone else can edit: code execution.
- **Unquoted YAML values**: `no`, `on`, `0755`, `1.10` don't load as the strings you wrote.
- **Logging the headers** or a URL with a token in it.
- **A new client per request**: a TLS handshake every call, and no connection limit.

## AWS ↔ GCP

Both clouds' SDKs implement this lesson for you on their own APIs: GCP client libraries page
with iterators over `next_page_token` and retry transient errors with exponential backoff
(`google.api_core.retry`); boto3 pages with `get_paginator(...)` and retries with a configured
mode (`standard` or `adaptive`, the latter adding client-side rate limiting). Both read
credentials from the environment chain, so tokens never appear in code. [l04](../l04-cloud-and-k8s-sdks/)
uses them. You still write this code yourself for internal APIs, SaaS tools and anything with
a plain REST interface.

## Check yourself

1. An API page has 37 items when you asked for 50, and a `next_page_token`. What do you do?
2. Which of these do you retry: a `GET` that timed out, a `POST` that timed out, a `404`, a
   `503`, a `401`? Why?
3. What does jitter add to exponential backoff, and why does it matter more for a CronJob
   that runs in 40 clusters than for a script you run by hand?
4. `requests.get(url)` has been running for 20 minutes. What's the most likely reason?
5. Why does PyYAML 6 refuse `yaml.load(text)` with no `Loader`, and what should you use
   instead?
6. A config file says `region: no` (for Norway). What does your program receive, and how do
   you prevent it?

<details>
<summary>Answers</summary>

1. Keep going: send the token back for the next page. Only a missing or empty token ends the
   list; a short page is normal (filtering, shard boundaries).
2. The `GET` timeout and the `503`: they're transient and a `GET` is idempotent. The `POST`
   only if the API supports an idempotency key, because it may already have been applied.
   Not the `404` or `401`: the same request gets the same answer.
3. Randomness, so clients that failed at the same moment don't all retry at the same moment.
   Forty CronJobs scheduled at the same minute fail together on a blip; without jitter their
   retries arrive in synchronised waves that can keep the API down.
4. `requests` has no default timeout and the server (or something in between) stopped sending
   without closing the connection. Always pass `timeout=`.
5. Because the old default loader could build arbitrary Python objects and call functions
   from tags, so loading untrusted YAML was code execution. Use `yaml.safe_load` (or
   `safe_load_all`).
6. `False`: YAML 1.1 reads `no` as a boolean. Quote it (`region: "no"`) and validate types at
   load time so a boolean where a string belongs is rejected instead of passed on.

</details>

## Further reading

- *Python for DevOps* (Gift, Behrman, Deza, Gheorghiu): ch. 2, "Automating Files and the
  Filesystem" (reading and writing JSON and YAML), and ch. 9, "Cloud Computing" (Python as the
  glue between services; concurrency choices). The book's YAML examples predate PyYAML 6's
  loader change; use `safe_load`.
- *Python Testing with pytest*, 2nd ed. (Okken): ch. 10, "Mocking" (plugins for faking HTTP
  services), which [l05](../l05-testing-with-pytest/) uses to test clients like this one.
- [httpx documentation](https://www.python-httpx.org/) (Clients, Timeouts, Transports);
  [requests: timeouts](https://requests.readthedocs.io/en/latest/user/advanced/#timeouts).
- [PyYAML documentation](https://pyyaml.org/wiki/PyYAMLDocumentation) and the
  [YAML 1.1 boolean type](https://yaml.org/type/bool.html).
- Python docs: [json](https://docs.python.org/3/library/json.html),
  [concurrent.futures](https://docs.python.org/3/library/concurrent.futures.html).
- MDN: [Retry-After](https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Retry-After),
  [429 Too Many Requests](https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Status/429).
- Google Cloud: [Retry strategy](https://cloud.google.com/storage/docs/retry-strategy)
  (exponential backoff and which requests are safe to retry).
