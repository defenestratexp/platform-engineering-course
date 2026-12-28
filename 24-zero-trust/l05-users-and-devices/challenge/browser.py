"""A scripted browser for the l05 lab. Run it inside the browser pod:

    kubectl --context k3d-practice -n m24-l05 exec -i deploy/browser -- \
        python3 - login alice@example.com zt-lab-password http://wiki.m24-l05.svc.cluster.local/ < browser.py

Modes (each prints one JSON object):
    get   <url> [Header: value]           one request, redirects NOT followed
    login <email> <password> <url>        follow the whole login flow like a browser would:
                                          proxy -> IdP login form -> post credentials ->
                                          approve (if asked) -> callback -> back to <url>
"""
import html
import json
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from http.cookiejar import CookieJar


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def fetch(opener, url, data=None, headers=None):
    req = urllib.request.Request(url, data=data, headers=headers or {})
    try:
        with opener.open(req, timeout=5) as r:
            return r.status, r.geturl(), r.read().decode(errors="replace"), dict(r.headers)
    except urllib.error.HTTPError as e:
        return e.code, url, e.read().decode(errors="replace"), dict(e.headers)
    except (urllib.error.URLError, OSError) as e:
        return None, url, str(e), {}


def mode_get(url, header=None):
    headers = {}
    if header:
        k, _, v = header.partition(":")
        headers[k.strip()] = v.strip()
    opener = urllib.request.build_opener(NoRedirect)
    status, _, body, hdrs = fetch(opener, url, headers=headers)
    return {"status": status, "body": body[:300], "location": hdrs.get("Location", "")}


def mode_login(email, password, url):
    jar = CookieJar()
    opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar))
    status, where, body, _ = fetch(opener, url)
    m = re.search(r'<form[^>]*action="([^"]+)"', body)
    if status != 200 or "password" not in body or not m:
        return {"status": status, "body": body[:300], "error": "did not land on a login form", "at": where}
    action = urllib.parse.urljoin(where, html.unescape(m.group(1)))
    form = urllib.parse.urlencode({"login": email, "password": password}).encode()
    status, where, body, _ = fetch(opener, action, data=form)
    # The IdP may ask the user to approve sharing their profile with the app: click "approve".
    req = re.search(r'name="req" value="([^"]+)"', body)
    if status == 200 and req and 'value="approve"' in body:
        form = urllib.parse.urlencode({"req": req.group(1), "approval": "approve"}).encode()
        status, where, body, _ = fetch(opener, where, data=form)
    ttl = None
    for c in jar:
        if c.name.startswith("_oauth2_proxy") and c.expires:
            ttl = int(c.expires - time.time())
    return {"status": status, "body": body[:300], "at": where, "session_cookie_ttl": ttl}


def main(argv):
    if len(argv) >= 2 and argv[0] == "get":
        out = mode_get(argv[1], argv[2] if len(argv) > 2 else None)
    elif len(argv) == 4 and argv[0] == "login":
        out = mode_login(argv[1], argv[2], argv[3])
    else:
        print(__doc__, file=sys.stderr)
        return 2
    print(json.dumps(out))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
