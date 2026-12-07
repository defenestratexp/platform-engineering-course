"""session-pool: keeps warm connections to rates so the pricing hot path never waits
for a handshake. Settings in /etc/edge/pool.conf."""
import asyncio, configparser, random, time


def conf():
    c = configparser.ConfigParser()
    c.read("/etc/edge/pool.conf")
    p = c["pool"]
    return p.get("target", "127.0.0.1:9000"), p.getint("min_idle"), p.getint("max_lifetime_s")


async def main():
    target, min_idle, lifetime = conf()
    host, port = target.split(":")
    conns, sem = [], asyncio.Semaphore(64)
    print(f"session-pool: target {target}, min_idle={min_idle}, max_lifetime={lifetime}s", flush=True)

    async def one():
        async with sem:
            try:
                r, w = await asyncio.wait_for(asyncio.open_connection(host, int(port)), 3)
                conns.append((time.monotonic() + random.uniform(lifetime / 2, lifetime), w))
            except (OSError, asyncio.TimeoutError):
                pass

    last = 0
    while True:
        now = time.monotonic()
        for c in [c for c in conns if c[0] < now]:
            conns.remove(c)
            c[1].close()
        want = min_idle - len(conns)
        if want > 0:
            await asyncio.gather(*(one() for _ in range(min(want, 256))))
        else:
            await asyncio.sleep(0.2)
        if now - last > 30:
            print(f"session-pool: {len(conns)} warm connections", flush=True)
            last = now

asyncio.run(main())
