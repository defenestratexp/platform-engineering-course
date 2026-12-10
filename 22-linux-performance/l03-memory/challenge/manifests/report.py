"""nightly-report: loads the day's index (held in memory the whole run), spills
SCRATCH_MB of sorted runs to /scratch, merges them back, and prints a summary."""
import hashlib
import os
import time

SCRATCH_MB = int(os.environ.get("SCRATCH_MB", "160"))
CHUNK = 4 * 1024 * 1024

index = [bytes([i % 251]) * 65536 for i in range(512)]   # ~32 MB, kept for the whole run
print(f"loaded index: {sum(map(len, index)) // 2**20} MB", flush=True)

os.makedirs("/scratch/runs", exist_ok=True)
written = 0
n = 0
while written < SCRATCH_MB * 2**20:
    with open(f"/scratch/runs/run-{n:04d}", "wb") as f:
        f.write(os.urandom(256) * (CHUNK // 256))
    written += CHUNK
    n += 1
    if n % 4 == 0:
        print(f"spilled {written // 2**20} MB in {n} runs", flush=True)
    time.sleep(1.0)

h = hashlib.sha256()
for i in range(n):
    p = f"/scratch/runs/run-{i:04d}"
    with open(p, "rb") as f:
        while chunk := f.read(1 << 20):
            h.update(chunk)
    os.remove(p)
print(f"report done runs={n} scratch_bytes={written} digest={h.hexdigest()[:12]}", flush=True)
