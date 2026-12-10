"""legacy-pricing: the old pricing instance, still listening on 127.0.0.1:9001 after its
worker pool wedged. It holds its listening socket open but never accepts."""
import socket
import time

with open("/proc/self/comm", "w") as f:
    f.write("legacy-pricing")
srv = socket.socket()
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(("127.0.0.1", 9001))
srv.listen(1)
# connections that arrived before the workers wedged, never picked up
held = []
for _ in range(4):
    c = socket.socket()
    c.setblocking(False)
    try:
        c.connect(("127.0.0.1", 9001))
    except BlockingIOError:
        pass
    held.append(c)
    time.sleep(0.1)
while True:
    time.sleep(60)
