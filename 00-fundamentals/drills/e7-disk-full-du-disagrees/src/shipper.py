"""shipper: appends service events to /data/spool/events.log for the log pipeline."""
import os, signal, time

PATH = "/data/spool/events.log"
log = open(PATH, "a", buffering=1)


def reopen(*_):
    global log
    log.close()
    log = open(PATH, "a", buffering=1)


signal.signal(signal.SIGHUP, reopen)
with open("/run/shipper.pid", "w") as f:
    f.write(str(os.getpid()))

# Replay the backlog from the last run, then follow live events.
line = "2026-11-23T23:59:59Z level=info svc=ingest event=upload.accepted bytes=8388608 client=10.40.2.17 " + "x" * 120 + "\n"
for _ in range(61 * 1024 * 1024 // len(line)):
    log.write(line)
log.flush()
n = 0
while True:
    n += 1
    log.write(f"{time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())} level=info svc=ingest event=heartbeat seq={n}\n")
    time.sleep(2)
