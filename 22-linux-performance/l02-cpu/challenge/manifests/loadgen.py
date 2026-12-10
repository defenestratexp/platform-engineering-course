"""Open-loop load: RATE requests per second for COUNT requests against URL, each on its
own thread so a slow answer doesn't delay the next request. Prints one JSON line."""
import json
import sys
import threading
import time
import urllib.request

URL, RATE, COUNT = sys.argv[1], float(sys.argv[2]), int(sys.argv[3])
lat, cpu, errs, lock = [], [], [], threading.Lock()


def one():
    t0 = time.monotonic()
    try:
        with urllib.request.urlopen(URL, timeout=5) as r:
            body = json.loads(r.read())
        ms = (time.monotonic() - t0) * 1000
        with lock:
            lat.append(ms)
            cpu.append(body.get("cpu_ms", 0))
    except Exception as e:  # noqa: BLE001
        with lock:
            errs.append(str(e))


threads = []
start = time.monotonic()
for i in range(COUNT):
    delay = start + i / RATE - time.monotonic()
    if delay > 0:
        time.sleep(delay)
    t = threading.Thread(target=one)
    t.start()
    threads.append(t)
for t in threads:
    t.join()
lat.sort()
pct = lambda p: round(lat[min(len(lat) - 1, int(p / 100 * len(lat)))], 1) if lat else None
print(json.dumps({"ok": len(lat), "errors": len(errs), "p50": pct(50), "p95": pct(95), "p99": pct(99),
                  "max": round(lat[-1], 1) if lat else None,
                  "min_cpu_ms": min(cpu) if cpu else None, "first_error": errs[0] if errs else None}))
