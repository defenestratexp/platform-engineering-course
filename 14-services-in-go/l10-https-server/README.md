# l10 A configured `http.Server`: TLS and timeouts

By the end you can replace `http.ListenAndServe` with an `http.Server` you configure
yourself, serve HTTPS with a certificate you generated, require TLS 1.3, route the server's
own error messages into your structured log, choose read, write and idle timeouts that
defend against slow clients, and keep private keys out of git.

## Why it matters on a platform team

`http.ListenAndServe` builds a server with **no timeouts at all**. A client that opens a
connection and sends one byte a minute holds a goroutine and a file descriptor for as long
as it likes; a few thousand of them exhaust the process. This "slow loris" pattern is one of
the first things a load test or a security scan finds. TLS settings, certificate handling
and where the server logs its own failures are equally routine review items, and they all
live on the `http.Server` struct.

## Concepts

### The convenience function and the struct

```go
http.ListenAndServe(":4000", h)
```

is shorthand for

```go
srv := &http.Server{Addr: ":4000", Handler: h}
srv.ListenAndServe()
```

with every other field at its zero value: no timeouts, default TLS settings, and errors
logged through the standard library's `log` package to stderr. Building the struct yourself
is the only way to change any of that.

### TLS in one paragraph

TLS gives the client two guarantees: the bytes are encrypted, and the server holds the
private key for a certificate the client trusts. A **certificate** binds a public key to
names (`localhost`, `notes.example.com`), signed by an issuer. In production the issuer is a
certificate authority the browser trusts. For local development you can sign the certificate
with its own key: a **self-signed** certificate. The browser warns about it, and `curl` needs
`-k` (or `--cacert cert.pem`) to accept it, but the encryption is the same.

Two ways to make one for `localhost`:

```bash
# OpenSSL: an ECDSA P-256 key and a 30-day certificate for localhost and 127.0.0.1
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 30 \
    -subj /CN=localhost -addext "subjectAltName=DNS:localhost,IP:127.0.0.1" \
    -keyout key.pem -out cert.pem

# Go's own generator, shipped in the toolchain's source tree
go run "$(go env GOROOT)/src/crypto/tls/generate_cert.go" --host=localhost --ecdsa-curve=P256
```

Modern clients ignore the certificate's CN and check only the **subjectAltName** list, so
that part matters. `mkcert` is a third option: it creates a local CA and adds it to your
system's trust store, so browsers stop warning.

The **private key** is the secret. Its file should be readable only by you (`0600`), it
never goes into git, and it never goes into a container image (l16) or into the binary
(l13). In Kubernetes it arrives as a Secret mounted at run time (l18).

### Serving HTTPS

```go
srv.ListenAndServeTLS("cert.pem", "key.pem")
```

The server now speaks only TLS on that port. A client that sends plain HTTP gets a short
`400 Bad Request` ("Client sent an HTTP request to an HTTPS server.") and the connection is
closed. Go enables HTTP/2 automatically for TLS servers.

`srv.TLSConfig` holds the TLS settings. The useful ones for a server:

- `MinVersion: tls.VersionTLS13` refuses anything older. TLS 1.3 has a shorter handshake
  and only modern cipher suites, which is why Go doesn't let you configure its suites at
  all. TLS 1.2 is still widely needed for public sites with old clients; for an internal
  service where you control the clients, 1.3 only is reasonable.
- `CurvePreferences` lists key-exchange groups in order. Go's defaults are already good
  (including post-quantum hybrid groups in recent versions); leave it alone unless you have
  a reason.

### The server's own error log

net/http logs some problems itself: TLS handshake failures, panics it recovered, `Accept`
errors. They go to `srv.ErrorLog`, a `*log.Logger`, and when that's nil, to the standard
logger on stderr, unstructured. Your log pipeline (l03) then sees two formats. The fix is an
adapter from slog:

```go
srv.ErrorLog = slog.NewLogLogger(logger.Handler(), slog.LevelError)
```

Every line net/http writes now goes through your handler as a record at ERROR.

### Timeouts

| Field | Clock starts | Clock stops | Defends against |
|---|---|---|---|
| `ReadHeaderTimeout` | connection accepted (or previous request done) | request headers read | clients that never finish sending headers |
| `ReadTimeout` | connection accepted | request body fully read | slow uploads; also bounds the headers |
| `WriteTimeout` | end of request headers (for TLS: end of the handshake in practice) | response written | clients that read the response very slowly, handlers that never finish |
| `IdleTimeout` | a response finishes on a keep-alive connection | next request starts | idle connections piling up |

Points that are easy to get wrong:

- The **TLS handshake** has to finish within the shortest of the read and write timeouts
  that are set. A client that connects and then says nothing is dropped when that runs
  out. With no timeouts it is never dropped.
- `WriteTimeout` should be **longer** than the read timeouts. Its clock is already running
  while a slow request body is being read, so a write timeout shorter than the read timeout
  can expire before the handler has written anything.
- When `WriteTimeout` fires, the client doesn't get a nice error: the connection is
  closed mid-response. The handler keeps running unless it watches its context. Use
  `http.TimeoutHandler` or context deadlines for "this handler must finish in N seconds".
- If `IdleTimeout` is zero, `ReadTimeout` is used for idle connections, and if that's zero
  too, idle connections live forever.
- `MaxHeaderBytes` (default 1 MB) caps request header size.

### Cookies on an HTTPS site

Once the site is HTTPS only, every cookie should carry the `Secure` attribute, so the
browser never sends it over plain HTTP, where anyone on the network path could read it.
With scs that's `sessions.Cookie.Secure = true`. Browsers treat `localhost` as a secure
context, so this works in development.

### Keeping the key out of git

`.gitignore` is a control: an entry like `assets/tls/` means `git add .` won't pick the key
up. Check it the way git sees it:

```bash
git check-ignore -v assets/tls/key.pem     # prints the rule that ignores it, or nothing
git ls-files | grep -E '\.pem$|\.key$'      # anything already tracked?
```

`.gitignore` doesn't untrack a file that is already committed, and a key that was ever
pushed must be treated as leaked: rotate it, don't just delete it.

## Try it

```go
package main

import (
	"crypto/tls"
	"log/slog"
	"net/http"
	"os"
	"time"
)

func main() {
	logger := slog.New(slog.NewJSONHandler(os.Stdout, nil))
	srv := &http.Server{
		Addr:              "localhost:8443",
		Handler:           http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.Write([]byte(r.Proto + "\n")) }),
		ErrorLog:          slog.NewLogLogger(logger.Handler(), slog.LevelError),
		TLSConfig:         &tls.Config{MinVersion: tls.VersionTLS13},
		ReadHeaderTimeout: 3 * time.Second,
	}
	logger.Error("stopped", "err", srv.ListenAndServeTLS("cert.pem", "key.pem"))
}
```

With a `cert.pem` and `key.pem` from one of the commands above in the same directory:

```bash
curl -k https://localhost:8443/              # HTTP/2.0
curl -i http://localhost:8443/               # 400: plain HTTP to an HTTPS port
curl -k --tls-max 1.2 https://localhost:8443/  # handshake fails; an ERROR record in the JSON log
time openssl s_client -connect localhost:8443 -quiet < <(sleep 30)   # cut off after ~3s
```

Remove `ReadHeaderTimeout` and run the `openssl` line again: it now waits the full 30
seconds, holding a connection the whole time.

## Common mistakes

- **`http: TLS handshake error from 127.0.0.1:51234: remote error: tls: unknown certificate`**
  in the log every time you use a browser. That's the browser rejecting your self-signed
  certificate; it's expected, and it's why you route these lines into your log properly.
- **`open ./assets/tls/cert.pem: no such file or directory`** at start-up. The paths are
  relative to the working directory, not to the binary.
- **`tls: failed to find any PEM data in key input`.** The cert and key arguments are
  swapped, or the file isn't PEM.
- **Browser: `NET::ERR_CERT_COMMON_NAME_INVALID`.** The certificate has no subjectAltName
  for the name you used.
- **A WriteTimeout shorter than ReadTimeout**: slow but legitimate uploads get their
  connection reset with no response.
- **The key committed "just once".** `git rm --cached` doesn't remove it from history.
  Rotate it.

## Check yourself

1. What does `http.ListenAndServe` set for `ReadTimeout`, and what follows from that?
2. Which timeout cuts off a client that connects to a TLS port and sends nothing?
3. Why should `WriteTimeout` be longer than `ReadTimeout`?
4. What does a client get when it sends plain HTTP to your HTTPS port?
5. Where do messages like "TLS handshake error" go if you don't set `ErrorLog`?
6. Why mark the session cookie `Secure` when the server only listens on HTTPS anyway?

<details>
<summary>Answers</summary>

1. Nothing: zero means no timeout. A client can hold a connection open indefinitely, so
   enough slow clients exhaust the server.
2. The handshake must complete within the read and write timeouts that are set (the
   smallest of them), so a silent client is dropped when that expires.
3. Its clock starts before the body is read, so it must cover the time spent reading the
   body plus the time to write the response.
4. A `400 Bad Request` explaining that it sent HTTP to an HTTPS server, then the connection
   is closed.
5. To the standard library's default logger on stderr, unstructured, outside your log
   format.
6. The cookie is sent by the browser to any URL on the host. Without `Secure`, a link or
   redirect to `http://` of the same host (another port, or a downgrade by an attacker on
   the network) would send it in clear text.

</details>

## Further reading

- *Let's Go* (Alex Edwards): ch. 9 (the `http.Server` struct, the server error log,
  self-signed certificates, HTTPS settings, timeouts).
- *Learning Go*, 2nd ed. (Jon Bodner): ch. 13 (the server section of the standard library
  chapter).
- [net/http `Server`](https://pkg.go.dev/net/http#Server) (every timeout field documented),
  [crypto/tls `Config`](https://pkg.go.dev/crypto/tls#Config),
  [log/slog `NewLogLogger`](https://pkg.go.dev/log/slog#NewLogLogger).
- Cloudflare blog: [The complete guide to Go net/http timeouts](https://blog.cloudflare.com/the-complete-guide-to-golang-net-http-timeouts/).
- [OWASP Transport Layer Security Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Transport_Layer_Security_Cheat_Sheet.html).
- MDN: [Set-Cookie `Secure`](https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/Set-Cookie#secure).
