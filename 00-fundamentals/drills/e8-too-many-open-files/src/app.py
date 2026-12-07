"""quotes: price-quote API. GET /quote?sym=ABC -> {"sym": "ABC", "price": ...}"""
import json, logging, time, zlib
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
from urllib.parse import urlparse, parse_qs

AUDIT_DIR = "/var/log/quotes"
audit_log = logging.getLogger("quotes.audit")
audit_log.setLevel(logging.INFO)
audit_log.propagate = False


def audit(client, sym, rid):
    # Compliance wants every quote in the day's audit file.
    day = time.strftime("%Y-%m-%d")
    handler = logging.FileHandler(f"{AUDIT_DIR}/audit-{day}.log")
    handler.setFormatter(logging.Formatter("%(asctime)s %(message)s"))
    audit_log.addHandler(handler)
    audit_log.info("quote client=%s sym=%s rid=%s", client, sym, rid)


class Quotes(BaseHTTPRequestHandler):
    def do_GET(self):
        u = urlparse(self.path)
        if u.path != "/quote":
            self.send_error(404)
            return
        q = parse_qs(u.query)
        sym = q.get("sym", ["ACME"])[0].upper()[:8]
        rid = q.get("rid", ["-"])[0][:64]
        audit(self.client_address[0], sym, rid)
        body = json.dumps({"sym": sym, "price": round(10 + zlib.crc32(sym.encode()) % 9000 / 100, 2)}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


if __name__ == "__main__":
    print("quotes: listening on :8080", flush=True)
    ThreadingHTTPServer(("0.0.0.0", 8080), Quotes).serve_forever()
