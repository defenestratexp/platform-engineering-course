"""ingest: receives uploads into /data/incoming, processes and removes them."""
import os, time

n = 0
while True:
    n += 1
    p = f"/data/incoming/upload-{n:06d}.bin"
    try:
        with open(p, "wb") as f:
            f.write(os.urandom(8 * 1024 * 1024))
        os.remove(p)
        print(f"ingest: upload {n} processed", flush=True)
    except OSError as e:
        print(f"ingest: upload {n} failed: {e}", flush=True)
        try:
            os.remove(p)
        except OSError:
            pass
    time.sleep(5)
