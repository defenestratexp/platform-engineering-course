"""box-7: an api process and five background workers sharing one small slot.

Runs as the container's main program. Each role is a child process that names itself
(writes /proc/self/comm), so ps, top and pidstat show the role name. The api writes one
line per request to stdout (docker logs). Don't read this file to solve the challenge:
the point is to find the answer from the outside, with the method.
"""
import base64
import json
import os
import signal
import subprocess
import sys
import time
import zlib

ROLES = ["indexer", "thumbnailer", "reportgen", "cachewarm", "mailer"]


def name_self(name):
    with open("/proc/self/comm", "w") as f:
        f.write(name)


def burn(cpu_seconds):
    end = time.thread_time() + cpu_seconds
    x = 0
    while time.thread_time() < end:
        x += 1
    return x


def api(fault):
    name_self("api")
    n = 0
    while True:
        n += 1
        t0 = time.monotonic()
        burn(0.040)
        err = ""
        try:
            # each request hands a small job to a short-lived helper process
            subprocess.run(["true"], check=True, timeout=5)
        except Exception as e:  # noqa: BLE001
            err = f"spawn helper: {e}"
        ms = (time.monotonic() - t0) * 1000
        stamp = time.strftime("%H:%M:%S")
        if err:
            print(f"{stamp} api request={n} status=500 latency_ms={ms:.0f} error=\"{err}\"", flush=True)
        else:
            print(f"{stamp} api request={n} status=200 latency_ms={ms:.0f}", flush=True)
        time.sleep(max(0.0, 0.5 - (time.monotonic() - t0)))


def idle(name):
    name_self(name)
    while True:
        burn(0.002)
        time.sleep(1)


def memhog(name):
    name_self(name)
    block = bytearray(110 * 1024 * 1024)
    for i in range(0, len(block), 4096):
        block[i] = 1
    while True:
        time.sleep(5)


def bursty(name):
    name_self(name)
    while True:
        time.sleep(8)
        burn(0.3)


def cpu_culprit(name):
    name_self(name)
    for _ in range(2):
        if os.fork() == 0:
            while True:
                burn(1.0)
    while True:
        burn(1.0)


def pids_culprit(name):
    name_self(name)
    kids = 0
    while True:
        try:
            subprocess.Popen(["sleep", "3600"], stdin=subprocess.DEVNULL,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            kids += 1
            time.sleep(0.05)
        except OSError:
            time.sleep(2)


def main():
    with open("/lab/scenario.dat") as f:
        sc = json.loads(zlib.decompress(base64.b64decode(f.read())))
    fault, culprit = sc["fault"], sc["culprit"]
    plan = {r: idle for r in ROLES}
    plan[sc["memhog"]] = memhog
    plan[sc["bursty"]] = bursty
    plan[culprit] = cpu_culprit if fault == "cpu" else pids_culprit

    children = []
    pid = os.fork()
    if pid == 0:
        api(fault)
        sys.exit(0)
    children.append(pid)
    time.sleep(3)  # api gets a few clean requests in before the workers start
    for role in ROLES:
        pid = os.fork()
        if pid == 0:
            plan[role](role)
            sys.exit(0)
        children.append(pid)

    def stop(*_):
        for p in children:
            try:
                os.killpg(0, signal.SIGKILL)
            except OSError:
                pass
        sys.exit(0)

    signal.signal(signal.SIGTERM, stop)
    name_self("supervisor")
    while True:
        try:
            os.waitpid(-1, 0)
        except ChildProcessError:
            time.sleep(1)


if __name__ == "__main__":
    main()
