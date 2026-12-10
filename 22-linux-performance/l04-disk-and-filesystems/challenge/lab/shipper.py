"""shipper: moves records from /spool/incoming to /spool/sent (shipping them is
simulated) and keeps the newest `retain_sent` of them in /spool/sent for replay.
Reads /etc/shipper/shipper.conf on every pass."""
import os
import time

with open("/proc/self/comm", "w") as f:
    f.write("shipper")
os.makedirs("/spool/sent", exist_ok=True)
os.makedirs("/spool/incoming", exist_ok=True)


def retain():
    try:
        for raw in open("/etc/shipper/shipper.conf"):
            k, _, v = raw.split("#", 1)[0].partition("=")
            if k.strip() == "retain_sent":
                v = v.strip()
                return None if v == "all" else max(0, int(v))
    except (OSError, ValueError):
        pass
    return None


while True:
    for name in sorted(os.listdir("/spool/incoming")):
        try:
            os.rename(f"/spool/incoming/{name}", f"/spool/sent/{name}")
        except OSError:
            pass
    keep = retain()
    if keep is not None:
        sent = sorted(os.listdir("/spool/sent"))
        for name in sent[:max(0, len(sent) - keep)]:
            try:
                os.remove(f"/spool/sent/{name}")
            except OSError:
                pass
    time.sleep(0.2)
