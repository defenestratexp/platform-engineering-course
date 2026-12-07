"""export-worker: pulls the full inventory and writes the nightly export."""
import configparser, json, sys, time, urllib.request

CONF = "/etc/export/export.conf"


def run_once():
    c = configparser.ConfigParser()
    c.read(CONF)
    url, size = c["source"]["url"], int(c["source"]["page_size"])
    out = c["output"]["path"]
    items, page = [], 1
    print(f"export-worker: export started, source {url}", flush=True)
    while True:
        with urllib.request.urlopen(f"{url}?page={page}&size={size}") as r:
            doc = json.load(r)
        items += doc["items"]
        if not doc["more"]:
            break
        page += 1
    with open(out, "w") as f:
        json.dump(items, f)
    print(f"export-worker: export complete: {len(items)} items", flush=True)


if __name__ == "__main__":
    if "--once" in sys.argv:
        run_once()
        sys.exit(0)
    while True:
        run_once()
        time.sleep(300)
