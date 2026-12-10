# A tiny HTTP service used by every workload in this lesson. GET / answers 200 with a small
# JSON body. With LOG_LEVEL=debug it also logs a steady stream of cache-probe lines, the
# way a service does when someone turns debug on during an incident and forgets it.
import http.server, json, logging, os, socket, sys, threading, time

APP = os.environ.get("APP", "app")
LEVEL = os.environ.get("LOG_LEVEL", "info").upper()
DATA = os.environ.get("DATA_DIR")
logging.basicConfig(stream=sys.stdout, level=getattr(logging, LEVEL, logging.INFO),
                    format="%(asctime)s %(levelname)s app=%(name)s %(message)s")
log = logging.getLogger(APP)


def chatter():
    n = 0
    while True:
        for _ in range(25):
            n += 1
            log.debug("cache probe key=sku-%07d hit=%s shard=%02d trace=%s", n, n % 3 == 0,
                      n % 16, format(n * 2654435761 % 2**64, "016x") * 6)
        time.sleep(0.25)


class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = {"app": APP, "pod": socket.gethostname()}
        if DATA:
            try:
                body["ledger"] = open(os.path.join(DATA, "token")).read().strip()
            except OSError:
                body["ledger"] = None
        b = json.dumps(body).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)
        log.info("GET %s 200", self.path)

    def log_message(self, *a):
        pass


if log.isEnabledFor(logging.DEBUG):
    threading.Thread(target=chatter, daemon=True).start()
log.info("listening on :8080 (log level %s)", LEVEL)
http.server.ThreadingHTTPServer(("", 8080), H).serve_forever()
