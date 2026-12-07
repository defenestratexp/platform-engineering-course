"""checkout: the real traffic. One fresh connection to rates per order."""
import socket, time

n = 0
while True:
    n += 1
    t0 = time.monotonic()
    try:
        s = socket.create_connection(("127.0.0.1", 9000), timeout=2)
        s.sendall(b"RATE EURUSD\n")
        s.recv(64)
        s.close()
        ms = (time.monotonic() - t0) * 1000
        print(f"checkout: order {n} priced in {ms:.0f} ms" + ("  SLOW" if ms > 500 else ""), flush=True)
    except OSError as e:
        print(f"checkout: order {n} FAILED after {time.monotonic() - t0:.1f}s: rates call: {e}", flush=True)
    time.sleep(1)
