"""Nightly reconciliation: loads every ledger page into memory before comparing them."""
import time

pages = []
print("batch: loading ledger pages", flush=True)
while True:
    pages.append(bytearray(4 * 1024 * 1024))  # one 4 MiB page
    if len(pages) % 8 == 0:
        print(f"batch: {len(pages) * 4} MiB loaded", flush=True)
    time.sleep(0.05)
