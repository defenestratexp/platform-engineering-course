# f02 Networking essentials

By the end you can do CIDR math in your head, trace a name lookup from the application to the
DNS server, tell from a single error whether a connection was refused or dropped, read an HTTP
exchange line by line, and take apart a TLS certificate chain with `openssl`.

## Why it matters on a platform team

Most "the service is down" tickets are a networking question in disguise: a name that resolves
differently inside the cluster, a port bound to the wrong address, a firewall that drops
instead of rejecting, a certificate missing a name. Pod, service and VPC ranges have to be
planned so they never overlap. Each layer fails with its own characteristic error, and
reading that error correctly saves an hour of guessing.

## Concepts

### IPv4 addresses and CIDR

An IPv4 address is 32 bits, written as four bytes in decimal: `10.20.17.5`. **CIDR**
(Classless Inter-Domain Routing) notation `10.20.16.0/20` means "the first 20 bits are the
network, the remaining 12 are hosts". So:

- Block size: 2^(32 − 20) = 4096 addresses.
- The `/20` boundary falls in the third byte: 20 = 8 + 8 + 4, so 4 bits of the third byte are
  network bits. Third-byte blocks are 2^4 = 16 wide: 0, 16, 32, 48... `10.20.16.0/20` covers
  `10.20.16.0` to `10.20.31.255`.
- Is `10.20.33.7` inside it? 33 is not in 16-31, so no.
- The **netmask** is the same thing written as an address: `/20` = `255.255.240.0`.

The quick method: find the byte where the prefix ends, compute the block size in that byte
(2^(bits left in that byte)), and round the address down to a multiple of it.

| Prefix | Addresses | Typical use |
|---|---|---|
| `/32` | 1 | a single host (a route or firewall rule for one IP) |
| `/28` | 16 | a tiny subnet |
| `/24` | 256 | a classic subnet |
| `/20` | 4,096 | a cloud subnet per zone |
| `/16` | 65,536 | a whole VPC |
| `/0` | everything | the default route, "anywhere" in a firewall rule |

In a cloud subnet you can't use every address: AWS reserves 5 per subnet, GCP 4 (network,
gateway and a few for the provider). Ranges to recognise on sight:

- **Private (RFC 1918):** `10.0.0.0/8`, `172.16.0.0/12` (172.16-172.31), `192.168.0.0/16`.
- **Shared address space (RFC 6598):** `100.64.0.0/10`, used by carrier NAT and often by
  cloud providers and Kubernetes add-ons for extra pod ranges.
- **Link-local:** `169.254.0.0/16`. `169.254.169.254` is the cloud **metadata service**, where
  instances fetch credentials. Protecting it is a security topic in its own right.
- **Loopback:** `127.0.0.0/8`. Traffic to it never leaves the host.

Why it matters: a Kubernetes cluster has a node range, a pod range and a service range. If any
two overlap with each other, or with a peered VPC or your office VPN, packets for one go to the
other and nothing errors. You just get timeouts.

Python is the easiest way to check your arithmetic:

```bash
python3 -c 'import ipaddress as i; n=i.ip_network("10.20.16.0/20"); print(n.netmask, n.num_addresses, n[0], n[-1], i.ip_address("10.20.33.7") in n)'
# 255.255.240.0 4096 10.20.16.0 10.20.31.255 False
```

### Routing in one paragraph

To send a packet, the kernel looks up the destination in its **routing table** and picks the
most specific matching route (the longest prefix). If the destination is on a directly
connected subnet, it finds the neighbour's hardware address (ARP for IPv4) and sends it
straight there. Otherwise it sends it to the route's **gateway**, usually the default route
`0.0.0.0/0`. `ip route get 10.20.17.5` tells you exactly which route, interface and source
address the kernel would use.

### Ports and sockets

An IP address gets a packet to a host; a **port** (a 16-bit number) gets it to a program. A
TCP connection is identified by five values, the **5-tuple**: protocol, source IP, source
port, destination IP, destination port. That is why one server port can carry thousands of
connections: each client brings a different source IP and port.

A server makes a **listening socket**: it binds an address and a port, then listens. The
address it binds matters:

- `127.0.0.1:8080` accepts connections only from this host (or this container's own network
  namespace).
- `0.0.0.0:8080` (or `[::]:8080`) accepts them on every interface.

A process inside a container that binds `127.0.0.1` can't be reached through a published
port, because the traffic arrives on the container's `eth0`, not on its loopback. This is one
of the most common "it works locally but not in the container" bugs.

Clients get a temporary **ephemeral port** from the kernel (on Linux,
`cat /proc/sys/net/ipv4/ip_local_port_range`). `ss -ltn` lists listening TCP sockets, and
`ss -tn` lists established ones.

### DNS: the resolution path

When a program calls `getaddrinfo("api.example.com")`, here is what happens on a typical
Linux host:

1. The C library reads **`/etc/nsswitch.conf`**. The `hosts:` line says which sources to try
   and in what order, typically `files dns` (sometimes with `myhostname` or `resolve`).
2. **`files`** means `/etc/hosts`. A match there wins and DNS is never asked.
3. **`dns`** means the stub resolver reads **`/etc/resolv.conf`**:
   - `nameserver` lines: which servers to ask (on systemd hosts often `127.0.0.53`, a local
     cache run by `systemd-resolved` that forwards upstream).
   - `search` line: domains to append to names that aren't fully qualified.
   - `options ndots:N`: a name with **fewer than N dots** is tried with each search domain
     *first*, and only then as written.
4. The resolver sends a UDP query (TCP for large answers) to the nameserver, which either
   answers from cache or walks the hierarchy (root, then `com.`, then `example.com.`) and
   caches the answer for its **TTL** (time to live, in seconds).

The search list explains a lot of Kubernetes behaviour. A pod's `resolv.conf` usually looks
like this:

```
nameserver 10.96.0.10
search shop.svc.cluster.local svc.cluster.local cluster.local
options ndots:5
```

Looking up `api.example.com` (two dots, fewer than five) tries
`api.example.com.shop.svc.cluster.local`, then `...svc.cluster.local`, then
`...cluster.local`, each one an NXDOMAIN round trip, and only then `api.example.com`. Ending a
name with a dot (`api.example.com.`) marks it **fully qualified** and skips the search list.

Three outcomes to tell apart:

| Answer | Meaning |
|---|---|
| `NXDOMAIN` | the name definitely doesn't exist (and that answer is cached too) |
| `NOERROR` with no answer records | the name exists, but not with that record type (e.g. an AAAA query for an IPv4-only name) |
| `SERVFAIL` or a timeout | the resolver or an upstream server is broken; says nothing about the name |

**`dig` is not your application.** `dig` talks DNS directly to the server in `resolv.conf`
(or the one you name with `@server`). It ignores `/etc/hosts` and `nsswitch.conf`, and it does
not apply the search list unless you pass `+search`. To see what an application would get,
use `getent hosts name` (or `getent ahosts`), which goes through the same C library path.

```bash
cat /etc/resolv.conf
getent hosts localhost                 # answered from /etc/hosts
dig +short example.com A               # straight DNS
dig example.com A +noall +answer       # the answer section with TTLs
dig @1.1.1.1 example.com A +short      # ask a specific server
dig no-such-host.invalid A | grep status       # status: NXDOMAIN (.invalid never exists)
dig +trace example.com A               # walk the hierarchy yourself
```

### TCP: the handshake, and refused vs timeout

A TCP connection starts with a three-way handshake:

1. Client sends **SYN** ("I want to connect, my sequence number is x").
2. Server sends **SYN-ACK** ("OK, mine is y, I got yours").
3. Client sends **ACK**. The connection is established; `connect()` returns.

The kernel does all of this. The server program only sees the result when it calls
`accept()`. The way a connection attempt fails tells you where to look:

| What the client sees | What happened on the wire | Where to look |
|---|---|---|
| **Connection refused** (immediately) | the SYN reached a host, and that host's kernel answered with **RST** because nothing listens on that port | the server process: is it running, which port and address did it bind? |
| **Timeout** (after seconds) | no answer at all: the SYN was dropped (firewall or security group with a drop rule, wrong route, host down, overlapping CIDR) | the network path and firewall rules |
| **No route to host** | an ICMP "unreachable" came back, often from a router or a firewall that rejects instead of dropping | routing and reject rules |
| **Connection reset** after connecting | the connection was established, then someone sent RST: the process crashed, a proxy couldn't reach its backend, or a protocol mismatch | the server or the proxy in front of it |

"Refused" is good news: you reached the host. "Timeout" means you never did. And "the port is
open" doesn't mean the right program is behind it: Docker's port publishing, a load balancer
or a proxy can complete the handshake on behalf of a backend that isn't there, and then reset
the connection.

```bash
curl -v http://127.0.0.1:1/             # Connection refused, instantly
curl -v --max-time 3 http://10.255.255.1/  # (an unrouted address) times out after 3s
timeout 3 bash -c '</dev/tcp/127.0.0.1/22' && echo open || echo closed   # no tools needed
```

### HTTP: anatomy of an exchange

HTTP/1.1 is text over a TCP (or TLS) connection. A request is a request line, headers, a
blank line, and an optional body:

```
GET /health HTTP/1.1
Host: api.example.com
User-Agent: curl/8.5.0
Accept: */*

```

The `Host` header is how one IP and port serves many sites, and it is how ingress controllers
and load balancers route. The response mirrors it:

```
HTTP/1.1 200 OK
Content-Type: text/plain
Content-Length: 3

ok
```

`curl -v` prints both: lines starting `>` were sent, `<` received, `*` are curl's own notes
(connection, TLS). Status classes:

| Class | Meaning | Examples that matter |
|---|---|---|
| 1xx | informational | `101 Switching Protocols` (WebSocket upgrade) |
| 2xx | success | `200`, `201 Created`, `204 No Content` |
| 3xx | go elsewhere | `301`/`308` permanent, `302`/`307` temporary, `304 Not Modified` |
| 4xx | the client's request is wrong | `400`, `401` not authenticated, `403` authenticated but not allowed, `404`, `429` rate limited |
| 5xx | the server side failed | `500` app error, `502` proxy got a bad answer from the backend, `503` no healthy backend, `504` proxy timed out waiting for the backend |

502, 503 and 504 usually come from a **proxy or load balancer**, not from your application.
When you see one, the question is "what's between the client and the app, and what did it see?"

```bash
curl -sS -o /dev/null -w 'code=%{http_code} connect=%{time_connect}s tls=%{time_appconnect}s total=%{time_total}s\n' https://example.com/
curl -sS -H 'Host: other.example.com' http://127.0.0.1:8080/    # test virtual hosting without DNS
curl -sS --resolve api.example.com:443:203.0.113.10 https://api.example.com/   # pin a name to an IP, TLS name checks still apply
```

### TLS: certificates, chains and names

TLS gives a connection three things: **encryption**, **integrity**, and **authentication** of
the server (and optionally the client, which is "mutual TLS"). Authentication is where things
break, so here is what the client checks.

The handshake, simplified (TLS 1.3):

1. The client sends **ClientHello**: supported versions and ciphers, a key share, and **SNI**
   (Server Name Indication), the hostname it wants. SNI is how one IP serves certificates
   for many names.
2. The server answers with its key share, then its **certificate chain**, and a signature
   proving it holds the private key for the first certificate.
3. The client **verifies the chain**, derives session keys, and both sides switch to
   encrypted application data.

A **certificate** binds a public key to names, signed by an issuer. Fields that matter:

- **Subject** and **Issuer**: who it is for, and who signed it.
- **Validity**: `notBefore` and `notAfter`. Outside that window, verification fails. A clock
  that is wrong on the client causes the same error.
- **Subject Alternative Name (SAN)**: the DNS names (and IPs) the certificate is valid for.
  Modern clients check **only the SAN**. The subject's Common Name (CN) is ignored for name
  matching by browsers, curl and Go. A certificate with `CN=api.example.com` and no matching
  SAN entry fails.
- **Basic Constraints** `CA:TRUE/FALSE`, **Key Usage** and **Extended Key Usage**
  (`serverAuth`): what the certificate may be used for.

**The chain.** Clients ship a **trust store**: a set of root CA certificates they trust.
Roots rarely sign server certificates directly; they sign **intermediate** CAs, which sign
**leaf** (server) certificates. For the client to build a path from the leaf to a root it
trusts, it needs every intermediate. The **server must send the leaf followed by its
intermediates** (not the root; the client already has it). If the server sends only the leaf,
curl, Go, Java and Python fail with "unable to get local issuer certificate". Some browsers
paper over this by fetching missing intermediates themselves, which is why "it works in
Chrome" proves nothing about the chain.

For nginx, `ssl_certificate` points at one file containing the leaf and then the
intermediates, in that order. Other servers take a separate "chain" file; read the docs.

**Inspecting with `openssl`.**

```bash
# What does the server send? (-servername sets SNI; without it you may get a default cert)
openssl s_client -connect example.com:443 -servername example.com -showcerts </dev/null

# Just the summary: chain depth, verify result
openssl s_client -connect example.com:443 -servername example.com </dev/null 2>/dev/null \
    | grep -E '^( [0-9] s:| *i:|Verify return code)'

# Decode the leaf the server sends
openssl s_client -connect example.com:443 -servername example.com </dev/null 2>/dev/null \
    | openssl x509 -noout -subject -issuer -dates -ext subjectAltName

# Does a file's cert expire within 30 days? (exit status 1 = yes)
openssl x509 -in cert.pem -noout -checkend $((30*86400))

# Verify a chain offline: leaf against a root, with the intermediate as untrusted help
openssl verify -CAfile root.crt -untrusted intermediate.crt leaf.crt
```

`s_client` uses the system trust store by default; add `-CAfile root.crt` to test against a
private root. Look at `Verify return code:` at the end: `0 (ok)` is the only good answer.

**Making certificates for a private CA.** A certificate is issued from a **certificate signing
request** (CSR): the requester generates a key pair, puts the public key and the requested
names into a CSR and signs it with the private key; the CA checks it and signs a certificate.
Extensions such as the SAN are added by the CA at signing time, so they go in an extensions
file handed to `openssl x509 -req`:

```bash
cat > leaf.ext <<'EOF'
basicConstraints = CA:false
extendedKeyUsage = serverAuth
subjectAltName = DNS:web.example.test, DNS:www.example.test
EOF
openssl req -new -newkey rsa:2048 -nodes -keyout web.key -out web.csr -subj '/CN=web.example.test'
openssl x509 -req -in web.csr -CA ca.crt -CAkey ca.key -CAcreateserial -days 90 \
    -extfile leaf.ext -out web.crt
openssl x509 -in web.crt -noout -ext subjectAltName -enddate
```

(This assumes a `ca.crt` and `ca.key` you made earlier, for example with
`openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.crt -days 365 -subj '/CN=Test CA'`.)

## Try it

1. CIDR by hand, then check with Python: what range does `172.20.64.0/18` cover? Is
   `172.20.130.1` in it? Do `10.0.0.0/16` and `10.0.128.0/17` overlap?
2. `cat /etc/nsswitch.conf | grep hosts`, `cat /etc/resolv.conf`. Add a line
   `127.0.0.1 fake.example.test` to `/etc/hosts` (with sudo), then compare
   `getent hosts fake.example.test` with `dig +short fake.example.test`. Remove the line.
3. Start a listener on loopback only: `python3 -m http.server 8099 --bind 127.0.0.1 &`.
   `ss -ltn | grep 8099` shows `127.0.0.1:8099`. `curl -sI http://127.0.0.1:8099/` works;
   `curl -sI http://$(hostname -I | awk '{print $1}'):8099/` is refused. Why refused and not
   a timeout? `kill %1`.
4. `curl -v https://example.com/ -o /dev/null` and identify: the TCP connect, the TLS
   version, the certificate subject and issuer, the request headers, the status line.
5. Run the `s_client` summary command above against two public sites. Note the chain depth
   and who issued each certificate.
6. Make a CA and a leaf with the commands above, but leave the SAN out. Serve it with
   `openssl s_server -accept 8443 -cert web.crt -key web.key -www &` and try
   `curl --cacert ca.crt --resolve web.example.test:8443:127.0.0.1 https://web.example.test:8443/`.
   Read the error. Reissue with the SAN and try again. `kill %1` and delete the files.

## Common mistakes

- **Testing DNS with `dig` and concluding the application sees the same thing.** It doesn't
  read `/etc/hosts` or apply search domains. Use `getent`.
- **Short names in Kubernetes with `ndots:5`.** Every external lookup costs several extra
  queries. Use fully qualified names (trailing dot) for hot external calls.
- **Binding to `127.0.0.1` inside a container.** The published port then resets or refuses.
- **"The port is open, so it's not the network."** A proxy or Docker's port forwarder can
  accept the connection and then fail to reach the backend. Look at what happens after the
  handshake.
- **Serving only the leaf certificate.** `curl: (60) SSL certificate problem: unable to get
  local issuer certificate`. Browsers may still work, which hides it.
- **Relying on the CN.** `curl: (60) SSL: no alternative certificate subject name matches
  target host name`. Put every name in the SAN.
- **Forgetting SNI when testing.** `openssl s_client` without `-servername` may show you a
  different (default) certificate from the one real clients get.
- **Overlapping CIDRs** between VPCs, pod ranges and VPNs. No error, just traffic that
  disappears.

## AWS ↔ GCP

| Concept | AWS | GCP |
|---|---|---|
| Private network | VPC (regional; subnets are per Availability Zone) | VPC network (global; subnets are regional) |
| Instance firewall | Security groups (stateful, allow-only: blocked traffic is dropped, so you see timeouts) | VPC firewall rules / firewall policies (allow and deny; denied traffic is dropped) |
| Subnet-level filter | Network ACLs (stateless) | none separate; use firewall rules |
| VPC DNS resolver | `169.254.169.253`, or the VPC base address + 2 | `169.254.169.254` (the metadata server also answers DNS) |
| Private DNS zones | Route 53 private hosted zones | Cloud DNS private zones |
| Managed certificates | AWS Certificate Manager (ACM) | Certificate Manager / Google-managed SSL certificates |
| L7 load balancer | Application Load Balancer (returns 502/503/504 itself) | External/Internal Application Load Balancer |
| Metadata service | `169.254.169.254` (IMDSv2 needs a session token) | `metadata.google.internal` / `169.254.169.254` (needs the `Metadata-Flavor: Google` header) |

## Check yourself

1. What range does `10.8.32.0/19` cover, and how many addresses is that?
2. A `curl` fails instantly with "Connection refused". Another fails after 30 seconds with a
   timeout. Where do you look first in each case?
3. `dig api.internal` returns an address but the application says it can't resolve
   `api.internal`. Name two reasons.
4. With `ndots:5` and three search domains, how many queries might a lookup of
   `www.example.com` cost before it succeeds?
5. A certificate has `CN=api.example.com` and SANs `www.example.com`. Does it work for
   `https://api.example.com`? Why?
6. A site works in a browser but `curl` says "unable to get local issuer certificate". What is
   wrong on the server, and how do you confirm it with `openssl`?

<details>
<summary>Answers</summary>

1. `/19` leaves 13 host bits: 8,192 addresses. In the third byte, 3 host bits make blocks of
   32: 0, 32, 64. So `10.8.32.0` to `10.8.63.255`.
2. Refused: you reached the host and nothing listens there; check the process, its port and
   bind address. Timeout: the packet never got an answer; check firewall rules and security
   groups, routes, whether the host is up, CIDR overlaps.
3. Any of: the application resolves through `nsswitch.conf`/`/etc/hosts` and a different
   `resolv.conf` (for example inside a container); a search domain or `ndots` setting changes
   which name is actually queried; the application's runtime has its own resolver or a cache;
   `dig` was pointed at a different server.
4. Up to four name lookups (three search domains, then the name as written), each usually an
   A and an AAAA query, so up to eight queries.
5. No. Clients match only against the SAN, and `api.example.com` isn't in it. The CN is
   ignored.
6. The server sends only the leaf, without the intermediate. `openssl s_client -showcerts`
   shows a single certificate, and `Verify return code` reports error 20 or 21. Browsers can
   fetch the missing intermediate on their own; curl doesn't.

</details>

## Further reading

- *Networking and Kubernetes* (James Strong and Vallery Lancey): ch. 1 (networking
  introduction: TCP/IP, the handshake, DNS, TLS), ch. 2 (Linux networking).
- *How Linux Works* (Brian Ward), 3rd ed.: ch. 9 (network and configuration), ch. 10
  (network applications and services).
- RFC 4632 (CIDR), RFC 1918 (private addresses), RFC 9110 (HTTP semantics and status codes),
  RFC 8446 (TLS 1.3), RFC 5280 (X.509 certificates and path validation).
- Man pages: `resolv.conf(5)`, `nsswitch.conf(5)`, `getent(1)`, `dig(1)`, `ss(8)`,
  `openssl-s_client(1)`, `openssl-x509(1)`, `openssl-verify(1)`.
- curl: [Everything curl](https://everything.curl.dev/), especially "SSL certificate
  verification".
- Kubernetes: [DNS for Services and Pods](https://kubernetes.io/docs/concepts/services-networking/dns-pod-service/).
