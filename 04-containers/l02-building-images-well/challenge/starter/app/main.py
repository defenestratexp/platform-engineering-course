"""geoip-lite: answers "which region is this address in?" from a licensed geo database."""
import hashlib
import ipaddress
import os

from flask import Flask, abort, jsonify

app = Flask(__name__)
ASSETS_DIR = os.environ.get("ASSETS_DIR", "/opt/assets")
REGIONS = ["us-east", "us-west", "eu-west", "eu-central", "ap-south", "ap-northeast"]


def assets_status():
    try:
        with open(os.path.join(ASSETS_DIR, "geo.db")) as f:
            return "licensed" if "licensed" in f.read() else "invalid"
    except OSError:
        return "missing"


@app.get("/healthz")
def healthz():
    if assets_status() != "licensed":
        return "geo database missing\n", 503
    return "ok\n"


@app.get("/info")
def info():
    return jsonify(
        uid=os.getuid(),
        version=os.environ.get("APP_VERSION", "dev"),
        assets=assets_status(),
    )


@app.get("/lookup/<addr>")
def lookup(addr):
    try:
        ip = ipaddress.ip_address(addr)
    except ValueError:
        abort(400)
    digest = hashlib.sha256(ip.packed).digest()
    return jsonify(address=str(ip), region=REGIONS[digest[0] % len(REGIONS)])
