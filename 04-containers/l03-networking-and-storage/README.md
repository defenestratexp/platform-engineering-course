# l03 Networking and storage: bridges, DNS, published ports, volumes, mounts and UIDs

By the end you can wire containers together with plain `docker run` so they find each other
by name, publish only what should be reachable, keep data across container replacement, and
run with a read-only root filesystem as a non-root user without tripping over mount
ownership.

[00 f04](../../00-fundamentals/f04-containers/) introduced networks, published ports and the
three kinds of mount. The Compose drills in this module
([a1-a6](../drills/)) practise the same ideas through `docker compose`. This lesson does it
by hand, one flag at a time, so you can see what Compose is doing for you, and it goes into
the mechanisms: the bridge, the embedded DNS server, the NAT rules, and how ownership crosses
a mount.

## Why it matters on a platform team

Kubernetes replaces Docker's networking and volume drivers with its own (CNI plugins, CSI
drivers), but the questions don't change: can this process resolve that name, which address
is it actually listening on, who owns the files on this volume, what happens to the data when
the pod is replaced, what breaks under `readOnlyRootFilesystem`. Platform engineers also run
plenty of plain containers: CI jobs, build agents, one-host tools, local test stacks. Knowing
the single-host model well is how you debug both.

## Concepts

### The default bridge, and why you shouldn't use it

When the Docker daemon starts it creates a Linux bridge device, `docker0`, and a network
named `bridge` on it (by default `172.17.0.0/16`, with the gateway `.1` on the bridge
itself). A container started without `--network` gets:

1. a new network namespace;
2. a **veth pair**, a virtual cable: one end becomes `eth0` inside the container, the other
   is plugged into `docker0` on the host;
3. an address from the subnet and a default route via the gateway;
4. outbound access through **masquerading** (source NAT to the host's address).

Containers on the same bridge can reach each other **by IP address only**. The default
bridge has no name resolution; the old `--link` flag that patched this by writing
`/etc/hosts` entries is legacy. So the default bridge gives you every container able to talk
to every other one, and none able to find another by name: the wrong default twice over.

### User-defined bridges and the embedded DNS server

`docker network create mynet` creates another bridge (`br-<id>`) with its own subnet. Two
things change for containers attached to it:

- **Name resolution.** Their `/etc/resolv.conf` points at `127.0.0.11`, a DNS server the
  daemon runs **inside each container's network namespace**. It answers for container names
  and **network aliases** (`--network-alias api`) on the networks the asking container
  shares, and forwards everything else to the host's resolvers. Names are scoped per network:
  a container can't resolve one it doesn't share a network with.
- **Isolation.** Containers on different user-defined networks can't reach each other at all.
  A container can join several (`docker network connect`), which is how you put a middle
  tier between a public front end and a database the front end must never touch.

A container's name is fixed, but an alias is a role: two containers can share an alias, and
the embedded DNS returns all their addresses. Compose gives every service an alias equal to
its service name; that's why `http://db:5432` works there.

Two other modes: `--network none` (loopback only, for jobs that must not talk to anything)
and `--network host` (no namespace: the process binds the host's ports directly, with no
isolation and no port mapping; only meaningful on Linux).

### Publishing a port: what actually happens

`-p 127.0.0.1:18080:8080` asks Docker to make `127.0.0.1:18080` on the host lead to port 8080
in the container. It does that two ways at once:

- **NAT rules.** In the `nat` table's `DOCKER` chain, a `DNAT` rule rewrites the
  destination of incoming packets for that host port to `<container-ip>:8080`, and the
  `filter` table gets an `ACCEPT` for the forwarded traffic.
  `sudo iptables -t nat -S DOCKER` shows them (on hosts using nftables, `sudo nft list
  ruleset`).
- **`docker-proxy`.** A small userland process listening on the host port, for the cases NAT
  can't handle, such as connections from the host to its own loopback address. You'll see
  one per published port in `ps`.

Consequences worth remembering:

- `-p 18080:8080` without an address binds **all interfaces**: the service is on your LAN or
  Wi-Fi. Bind to `127.0.0.1` unless it really should be reachable from other machines.
- Docker's rules are evaluated **before** host firewalls like `ufw` or `firewalld` see the
  forwarded traffic, so "the firewall blocks it" is not a protection for a published port.
- Publishing is for traffic from **outside**. Containers on the same network talk to each
  other's container ports directly; they never need `-p`. A database that only the API uses
  should publish nothing.
- `EXPOSE` publishes nothing (f04); `-P` publishes every exposed port on a random host port.

### Three kinds of mount

| | Named volume | Bind mount | tmpfs |
|---|---|---|---|
| Lives in | Docker's storage area (`docker volume inspect` shows the `Mountpoint`) | any host path you name | memory |
| Created by | `docker volume create`, or on first use | you (the host path must exist with `--mount`) | each container start |
| Survives the container | yes | yes (it's the host's) | no |
| First mount over a non-empty image directory | the volume is **filled with the image's files and their ownership** if it is empty | the host directory **hides** the image's files | hides them |
| Typical use | databases, state | config files in, artifacts out, the dev loop | scratch space, `/tmp` under a read-only root |

Two syntaxes. `-v name:/path` and `-v /host/path:/path` are short and forgiving; when a bind
source doesn't exist, `-v` silently creates it as an empty root-owned directory. `--mount
type=bind,src=...,dst=...` is explicit and **fails** instead (`bind source path does not
exist`). Prefer `--mount` in scripts. `-v /path` with no name creates an **anonymous
volume**: a new one, with a random name, for every container. Replace the container and the
data is still on disk but nothing points at it any more.

A `tmpfs` (`--tmpfs /tmp` or `--mount type=tmpfs,dst=/tmp,tmpfs-size=16m`) is mounted mode
`1777` with `nosuid,nodev,noexec`, and its size counts against the container's memory limit.

### Ownership across a mount

The kernel checks permissions with numbers, not names, and a mount doesn't translate them
(without a user namespace, l04). So for a process running as UID 10001 in the container:

- In a **named volume** that was empty when first mounted over an image directory owned by
  10001, files are 10001's: writing works. Mount the same empty volume somewhere the image
  doesn't have (or has as root), and the volume's root directory is owned by root: `Permission
  denied`.
- In a **bind mount**, ownership is whatever the host says. A host directory owned by UID
  1000 with mode `755` is read-only to UID 10001. Files the container creates show up on the
  host owned by 10001, which may be nobody you know.

The fixes, best first: run the container as the UID that owns the host directory
(`--user "$(id -u):$(id -g)"`, if the image tolerates an arbitrary UID); make the host
directory owned by, or group-writable for, the container's UID or GID; use a named volume
instead of a bind mount. The fix that always "works" and is always wrong: `chmod 777`, which
lets every user on the host tamper with what the container reads and writes.

### Read-only root filesystems

`--read-only` mounts the container's root filesystem read-only. Malware can't drop files,
the app can't change its own code, and "works on my container" drift can't happen. The cost
is finding every place the program writes and giving it exactly those:

- `/tmp` and other scratch paths: `tmpfs`;
- state: a named volume;
- output for the host: a bind mount.

Programs write in surprising places: pid files, caches under `$HOME`, `/var/run`, language
runtimes' compiled caches (Python silently skips `.pyc` files; others fail). Run it read-only
on day one and read the first `Read-only file system` error. In Kubernetes this is
`securityContext.readOnlyRootFilesystem: true` plus `emptyDir` volumes, which most pod
security policies require ([11 l04](../../11-devsecops/l04-hardening-clusters-and-workloads/)).

## Try it

You need Docker on Linux, and `sudo` for the firewall rules.

```bash
docker pull alpine:3.22
docker pull python:3.12-slim

# 1. The default bridge has no names; a user-defined one does.
docker run -d --name course-m04-demo-b alpine:3.22 sleep 600
docker run --rm alpine:3.22 ping -c1 -W1 course-m04-demo-b     # ping: bad address
docker network create course-m04-demo-net
docker run -d --name course-m04-demo-a --network course-m04-demo-net --network-alias db alpine:3.22 sleep 600
docker run --rm --network course-m04-demo-net alpine:3.22 sh -c 'cat /etc/resolv.conf; nslookup db'
#   nameserver 127.0.0.11, and db resolves to course-m04-demo-a's address

# 2. A published port: the NAT rule, the proxy, and docker port.
docker run -d --name course-m04-demo-web -p 127.0.0.1:18439:8000 python:3.12-slim python -m http.server 8000
sleep 2; curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:18439/    # 200
sudo iptables -t nat -S DOCKER | grep 18439          # -j DNAT --to-destination 172.17.x.x:8000
pgrep -a docker-proxy | grep 18439
docker port course-m04-demo-web                      # 8000/tcp -> 127.0.0.1:18439
docker rm -f course-m04-demo-a course-m04-demo-b course-m04-demo-web
docker network rm course-m04-demo-net
```

```bash
# 3. Volumes are pre-filled from the image; bind mounts hide it.
docker run --rm -v course-m04-demo-vol:/etc/apk alpine:3.22 ls /etc/apk      # the image's files
mkdir -p /tmp/l03-empty
docker run --rm --mount type=bind,src=/tmp/l03-empty,dst=/etc/apk alpine:3.22 ls /etc/apk   # nothing
docker run --rm --mount type=bind,src=/tmp/l03-nope,dst=/x alpine:3.22 true   # fails: source must exist
docker volume rm course-m04-demo-vol

# 4. Ownership across a bind mount.
docker run --rm --user 10001 --mount type=bind,src=/tmp/l03-empty,dst=/out alpine:3.22 touch /out/f
#   touch: /out/f: Permission denied
docker run --rm --user "$(id -u):$(id -g)" --mount type=bind,src=/tmp/l03-empty,dst=/out alpine:3.22 touch /out/f
ls -ln /tmp/l03-empty                                 # owned by your UID
rm -rf /tmp/l03-empty

# 5. Read-only root, and a tmpfs where writes are needed.
docker run --rm --read-only alpine:3.22 touch /tmp/x            # Read-only file system
docker run --rm --read-only --tmpfs /tmp alpine:3.22 sh -c 'touch /tmp/x && stat -c %a /tmp && mount | grep " /tmp "'
```

## Common mistakes

- **Two containers on the default bridge, talking by name.** `Name or service not known`, or
  `bad address`. Create a network.
- **Resolving a container name from the host.** The embedded DNS server lives inside the
  containers' namespaces; the host can't use it. From the host, use the published port.
- **Publishing the database "to debug it" and forgetting.** It's now on every interface, and
  host firewalls don't cover it.
- **`-v /data` (no name) for state.** An anonymous volume per container; the data is
  "gone" after the next `docker rm` and `docker run`, and orphaned volumes pile up.
- **Mounting a named volume where the image has nothing (or root-owned) and running
  non-root.** The volume root is root-owned: `Permission denied` or `unable to open database
  file`.
- **`-v ./data:/data` with a typo in the path.** `-v` creates an empty root-owned directory
  and the app starts with no data. Use `--mount`, which fails.
- **`chmod -R 777` on a bind-mounted directory.** It works and it's a finding in every
  review. Match the UID or GID instead.
- **`--read-only` without a writable `/tmp`.** `OSError: [Errno 30] Read-only file system`
  at startup.

## AWS ↔ GCP

| Concept | AWS | GCP |
|---|---|---|
| Containers on one host by name | ECS tasks in `awsvpc` mode get their own ENI; service discovery via Cloud Map | Cloud Run services call each other by URL; on GCE, plain Docker as here |
| Persistent volume for a container | EBS volume (EKS via the EBS CSI driver), EFS for shared | Persistent Disk (GKE via the PD CSI driver), Filestore for shared |
| Scratch space | ECS task ephemeral storage; Kubernetes `emptyDir` | the same `emptyDir`; Cloud Run's in-memory filesystem |
| Read-only root | ECS `readonlyRootFilesystem` in the task definition | Kubernetes `readOnlyRootFilesystem` (GKE Autopilot allows it, and policy often requires it) |

## Check yourself

1. Why can two containers on the default bridge ping each other's IPs but not names?
2. Where does the embedded DNS server run, and which names does it answer for?
3. `-p 8080:80` versus `-p 127.0.0.1:8080:80`: what's the difference, and why might `ufw`
   not save you in the first case?
4. A container replaced by the same `docker run` command has lost its data, but `docker
   volume ls` shows a growing list of volumes with long hex names. What happened?
5. A non-root container can't write to a bind-mounted host directory. Give two fixes that
   don't involve `777`.
6. What do you need to add for a typical service to run under `--read-only`?

<details>
<summary>Answers</summary>

1. The default `bridge` network has no name resolution; only user-defined networks get the
   embedded DNS server. The containers share a bridge, so IP traffic works.
2. Inside each container's network namespace, at `127.0.0.11`. It answers for the names and
   aliases of containers on the networks the asking container is attached to, and forwards
   other queries to the host's resolvers.
3. Without an address Docker binds every host interface, so the port is reachable from the
   network; with `127.0.0.1` only local processes reach it. Docker's own NAT and filter rules
   handle the traffic before `ufw`'s rules apply to it.
4. The data was in an anonymous volume (`-v /path`, or a `VOLUME` in the image with nothing
   mounted there). Each new container got a fresh one; the old ones are orphaned, still on
   disk. Use a named volume.
5. Run the container with the UID (and GID) that owns the directory (`--user "$(id -u):$(id
   -g)"`); or make the directory owned by, or group-writable for, the container's UID/GID; or
   use a named volume instead.
6. A writable `tmpfs` for scratch paths (`/tmp`), a volume for state, and bind mounts for
   anything the host must see. Find them by running read-only and reading the errors.

</details>

## The challenge

[challenge/README.md](challenge/README.md): a notes app, an API and a web front end, launched
by a shell script with plain `docker run`. The front end can't find the API, the API crashes
under the read-only policy, notes vanish whenever the containers are replaced, and exports to
the host fail with `Permission denied`. Rewrite `run.sh` so all of it works, with nothing
world-writable and nothing published that shouldn't be.

## Further reading

- *The Ultimate Docker Container Book*, 4th ed. (Gabriel N. Schenker): ch. 10 "Using
  Single-Host Networking" (the container network model, bridges, embedded DNS, host and none
  networks, publishing ports), ch. 5 "Data Volumes and Configuration" (volumes, bind mounts,
  `VOLUME`), and ch. 13 "Securing Containers" (read-only filesystems, non-root users).
- Docker docs: [Networking overview](https://docs.docker.com/engine/network/),
  [Bridge network driver](https://docs.docker.com/engine/network/drivers/bridge/),
  [Port publishing and mapping](https://docs.docker.com/engine/network/port-publishing/),
  [Packet filtering and firewalls](https://docs.docker.com/engine/network/packet-filtering-firewalls/),
  [Volumes](https://docs.docker.com/engine/storage/volumes/),
  [Bind mounts](https://docs.docker.com/engine/storage/bind-mounts/),
  [tmpfs mounts](https://docs.docker.com/engine/storage/tmpfs/).
- Man pages: `veth(4)`, `ip-link(8)`, `iptables-extensions(8)` (DNAT), `mount(8)`.
- Kubernetes: [Volumes (emptyDir)](https://kubernetes.io/docs/concepts/storage/volumes/#emptydir),
  [Configure a security context (fsGroup)](https://kubernetes.io/docs/tasks/configure-pod-container/security-context/).
