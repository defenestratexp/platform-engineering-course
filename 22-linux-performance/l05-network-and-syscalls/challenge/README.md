# l05 challenge: every quote takes 400 ms, and quotes is doing nothing

**Type:** break/fix, measured. **Time:** 30-45 minutes. **Needs:** Docker, `curl`,
`python3`. The service runs in container `m22-l05`, published on `127.0.0.1:18522` only.

## The ticket

> **QUOTE-230** · Priority: high
>
> Since the pricing migration last week, every call to `quotes` takes about 400 ms. It used
> to be single-digit milliseconds. CPU on the box is near zero, there are no errors, every
> quote comes back correct, and the quotes logs say nothing at all. Pricing says their new
> service answers in under a millisecond.
>
> The old pricing instance (`legacy-pricing`) is still running on the box; its team is
> decommissioning it next sprint and asked that nobody touch it until then.
>
> Target: **p99 ≤ 50 ms**.

## Setup

```bash
./setup.sh
curl -s -w '  %{time_total}s\n' 'http://127.0.0.1:18522/quote?sku=4711'
docker exec -it m22-l05 sh
```

Inside the box: `ps`, `strace`, `ss`, `nstat`, `lsof` and `/proc` are available, and the
container has `CAP_SYS_PTRACE`, so `strace -p` works there. The quotes configuration is
`work/conf/quotes.ini` on your machine, mounted at `/etc/quotes/` in the box; quotes
re-reads it when it changes.

## Done when

`./verify.sh` prints PASS. It sends 60 requests from your machine and requires:

- no errors, and **p99 ≤ 50 ms**;
- `legacy-pricing` still running and still listening;
- no connection attempt dropped at a full listen queue in the box during the run
  (`TcpExtListenOverflows` doesn't move). A fix that only makes the waiting shorter doesn't
  count.

## Rules

- No AI assistance.
- Before changing anything, record in `MY-NOTES.md`: the syscall quotes is waiting in, for
  how long, on which address and port, and the `ss` line that explains why. Then the counter
  that proves it.
- Don't stop, change or reconfigure `legacy-pricing` or `pricing`, and don't edit `lab/` or
  `verify.sh`.

## Clean up

```bash
./teardown.sh
ss -ltn 'sport = :18522'      # nothing should be listening any more
```
