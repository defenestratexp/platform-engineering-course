"""rates: answers 'RATE <pair>' with the current rate. One request per line."""
import asyncio, zlib


async def handle(r, w):
    try:
        while line := await r.readline():
            pair = line.decode().split()[-1] if line.split() else "EURUSD"
            w.write(f"{pair} {1 + zlib.crc32(pair.encode()) % 1000 / 1000:.4f}\n".encode())
            await w.drain()
    except (ConnectionError, OSError):
        pass
    finally:
        w.close()


async def main():
    srv = await asyncio.start_server(handle, "0.0.0.0", 9000, backlog=1024)
    print("rates: listening on :9000", flush=True)
    await srv.serve_forever()

asyncio.run(main())
