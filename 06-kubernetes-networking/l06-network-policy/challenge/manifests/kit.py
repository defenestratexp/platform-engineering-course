"""Tiny multi-port server and connectivity prober for m06-l06.

  python3 kit.py serve            listen on every port in $PORTS (HTTP, one line reply)
  python3 kit.py probe T [T ...]  probe targets in parallel and print one line each:
      host:port   TCP connect within 3s       -> "OK host:port" / "FAIL host:port <why>"
      dns:name    resolve the name within 3s  -> "OK dns:name"  / "FAIL dns:name <why>"
"""
import http.server
import os
import socket
import sys
import threading

TIMEOUT = 3.0


def serve():
    tier = os.environ.get("TIER", "?")
    ports = [int(p) for p in os.environ.get("PORTS", "").split()]

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            body = f"tier={tier} port={self.server.server_address[1]}\n".encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args):
            pass

    for port in ports:
        srv = http.server.ThreadingHTTPServer(("0.0.0.0", port), Handler)
        threading.Thread(target=srv.serve_forever, daemon=True).start()
    print(f"{tier} listening on {ports}", flush=True)
    threading.Event().wait()


def probe_one(target, results, i):
    try:
        if target.startswith("dns:"):
            name = target[4:]
            # getaddrinfo has no timeout of its own; run it in a thread and wait.
            out = {}

            def look():
                try:
                    out["r"] = socket.getaddrinfo(name, None)
                except Exception as e:
                    out["e"] = e

            t = threading.Thread(target=look, daemon=True)
            t.start()
            t.join(TIMEOUT + 2)
            if "e" in out:
                raise out["e"]
            if "r" not in out:
                raise TimeoutError("lookup did not finish")
        else:
            host, port = target.rsplit(":", 1)
            with socket.create_connection((host, int(port)), timeout=TIMEOUT):
                pass
        results[i] = f"OK {target}"
    except Exception as e:  # report every failure the same way
        results[i] = f"FAIL {target} {type(e).__name__}"


def probe(targets):
    results = [None] * len(targets)
    threads = [threading.Thread(target=probe_one, args=(t, results, i)) for i, t in enumerate(targets)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    print("\n".join(results))


if __name__ == "__main__":
    if sys.argv[1:2] == ["serve"]:
        serve()
    elif sys.argv[1:2] == ["probe"]:
        probe(sys.argv[2:])
    else:
        sys.exit(__doc__)
