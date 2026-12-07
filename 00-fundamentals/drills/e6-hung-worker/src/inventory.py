"""inventory: the stock service. HTTP API on 8080; replication listener on 9090."""
import json, socket, threading
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
from urllib.parse import urlparse, parse_qs

ITEMS = [{"sku": f"SKU-{i:05d}", "qty": (i * 37) % 500} for i in range(1, 251)]


class Api(BaseHTTPRequestHandler):
    def do_GET(self):
        u = urlparse(self.path)
        if u.path != "/v1/items":
            self.send_error(404)
            return
        q = parse_qs(u.query)
        page, size = int(q.get("page", ["1"])[0]), int(q.get("size", ["50"])[0])
        chunk = ITEMS[(page - 1) * size: page * size]
        body = json.dumps({"page": page, "items": chunk, "more": page * size < len(ITEMS)}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


def replication_listener():
    # Replica peers attach here for the change stream.
    s = socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("0.0.0.0", 9090))
    s.listen(64)
    threading.Event().wait()


threading.Thread(target=replication_listener, daemon=True).start()
print("inventory: serving", flush=True)
ThreadingHTTPServer(("0.0.0.0", 8080), Api).serve_forever()
