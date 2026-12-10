"""pricing: answers 'PRICE <sku>' with a price, one request per connection."""
import socketserver
import zlib

with open("/proc/self/comm", "w") as f:
    f.write("pricing")


class H(socketserver.StreamRequestHandler):
    def handle(self):
        line = self.rfile.readline().decode().split()
        sku = line[1] if len(line) == 2 else "?"
        self.wfile.write(f"{(zlib.crc32(sku.encode()) % 10000) / 100:.2f}\n".encode())


socketserver.ThreadingTCPServer.allow_reuse_address = True
socketserver.ThreadingTCPServer(("127.0.0.1", 9002), H).serve_forever()
