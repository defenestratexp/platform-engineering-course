"""A print spooler: hands each job to render-job.sh in the background, twice a second.

GET /stats returns how many jobs it has started.
"""
import http.server
import json
import subprocess
import threading
import time

started = 0


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = (json.dumps({"jobs_started": started}) + "\n").encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


def main():
    global started
    server = http.server.ThreadingHTTPServer(("0.0.0.0", 8080), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    print("spooler: listening on :8080", flush=True)
    job = 0
    while True:
        job += 1
        # Fire and forget: the shell backgrounds the renderer and returns at once.
        subprocess.run(["sh", "-c", f"/usr/local/bin/render-job.sh {job} &"], check=False)
        started += 1
        time.sleep(0.5)


if __name__ == "__main__":
    main()
