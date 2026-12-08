"""A pretend API gateway: serves its routing table and a health check.

It shuts down cleanly on SIGTERM: stops accepting connections and exits 0.
"""
import http.server
import json
import signal
import sys
import threading

ROUTES_FILE = "/tmp/gateway/routes"


def load_routes():
    routes = {}
    with open(ROUTES_FILE) as f:
        for line in f:
            name, _, target = line.strip().partition(" ")
            if name:
                routes[name] = target
    return routes


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        try:
            routes = load_routes()
        except OSError:
            self.send_response(503)
            self.end_headers()
            self.wfile.write(b"routing table missing: was the entrypoint skipped?\n")
            return
        if self.path == "/healthz":
            body = f"ok {len(routes)} routes\n".encode()
        else:
            body = (json.dumps(routes, sort_keys=True) + "\n").encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


def main():
    server = http.server.ThreadingHTTPServer(("0.0.0.0", 8080), Handler)

    def on_term(signum, frame):
        print("gateway: SIGTERM received, shutting down", flush=True)
        threading.Thread(target=server.shutdown).start()

    signal.signal(signal.SIGTERM, on_term)
    print("gateway: listening on :8080", flush=True)
    server.serve_forever()
    server.server_close()
    print("gateway: stopped cleanly", flush=True)
    sys.exit(0)


if __name__ == "__main__":
    main()
