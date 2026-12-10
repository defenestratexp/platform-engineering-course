# l03 notes

## Why the report was short
What the request log showed for the starter on the `clean` scenario, and the line that ended
the loop early:

## Timeouts
What the starter's `timeout=None` did on the `slow` scenario, and what httpx does by default:

## Retries
Which failures I retry and which I don't, and why `400`/`401` are different from `503`:

My backoff schedule, and how `Retry-After` changes it:

## Secrets
Where the token leaked, and how I made sure it can't leak through a log line or an exception:

## YAML
What `yaml.load(f, Loader=yaml.Loader)` would do with a `!!python/object/apply` tag, and what
the safe loader does instead:

## What verify.sh caught that I missed

## What I'd check first in someone else's API client
