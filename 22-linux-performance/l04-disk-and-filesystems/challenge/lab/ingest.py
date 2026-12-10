"""ingest: accepts records (simulated, ~100 per second), stores each one as a file in
/spool/incoming for the shipper, and appends an audit line to /var/log/app/ingest.log.
A record is only accepted if both writes succeed. SIGHUP reopens the log file.
Status (accepted, errors, last error) is rewritten every second in /run/ingest/status."""
import json
import os
import signal
import time

LOG = "/var/log/app/ingest.log"
with open("/proc/self/comm", "w") as f:
    f.write("ingest")

log = open(LOG, "a", buffering=1)
reopen = False


def on_hup(*_):
    global reopen
    reopen = True


signal.signal(signal.SIGHUP, on_hup)

# replay the backlog from the previous run into the audit log
line = "replay " + "r" * 100 + "\n"
for _ in range(int(7.4 * 2**20) // len(line)):
    log.write(line)
log.flush()

os.makedirs("/spool/incoming", exist_ok=True)
os.makedirs("/run/ingest", exist_ok=True)
with open("/run/ingest/pid", "w") as f:
    f.write(str(os.getpid()))
accepted = errors = seq = 0
last_error = ""
last_status = 0.0
while True:
    if reopen:
        reopen = False
        try:
            new = open(LOG, "a", buffering=1)
            log.close()
            log = new
        except OSError as e:
            last_error = f"reopen log: {e}"
    t0 = time.monotonic()
    seq += 1
    rec = json.dumps({"seq": seq, "ts": time.time(), "item": "sku-%05d" % (seq % 99991)})
    try:
        with open(f"/spool/incoming/rec-{seq:09d}.json", "w") as f:
            f.write(rec)
        log.write(f"{time.strftime('%H:%M:%S')} accepted seq={seq} bytes={len(rec)}\n")
        accepted += 1
    except OSError as e:
        errors += 1
        last_error = str(e)
        time.sleep(0.05)
    if t0 - last_status >= 1:
        last_status = t0
        with open("/run/ingest/status.tmp", "w") as f:
            json.dump({"accepted": accepted, "errors": errors, "last_error": last_error}, f)
        os.replace("/run/ingest/status.tmp", "/run/ingest/status")
    time.sleep(max(0.0, 0.01 - (time.monotonic() - t0)))
