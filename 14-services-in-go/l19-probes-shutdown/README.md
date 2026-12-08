# l19 Health endpoints, probes and graceful shutdown

By the end you can give a Go service separate liveness and readiness endpoints, configure
Kubernetes probes that use them with timeouts that fit, and shut the server down on
`SIGTERM` so that a rollout or a node drain finishes the requests already in flight instead
of cutting them off.

## Why it matters on a platform team

Probes are the most copied and least understood part of a Deployment. A liveness probe that
checks the database turns a thirty-second database blip into every pod in the fleet
restarting at once. A probe with the default one-second timeout fails whenever a node is busy,
and the restarts make the node busier. A server that exits the moment it gets `SIGTERM`
drops a slice of requests on every deploy, which shows up as an error-rate spike nobody can
explain because "the deploy succeeded". Platform teams set the defaults in templates and
charts, and get paged for all three.

## Concepts

### Three probes, three questions

The kubelet on each node runs probes against each container. Each answers a different
question and has a different consequence:

| Probe | Question | When it fails |
|---|---|---|
| **liveness** | Is this process wedged beyond recovery? | the kubelet **kills and restarts** the container |
| **readiness** | Should this pod receive traffic right now? | the pod is **removed from Service endpoints**; nothing restarts |
| **startup** | Has the app finished starting? | until it succeeds, liveness and readiness are not run; if it never succeeds, restart |

The consequences decide what each endpoint may check:

- **Liveness checks only the process itself.** If the handler can run and answer, the
  process is alive. Never check a dependency: if the database is down, restarting the web
  pods doesn't fix the database, and every pod restarting at once (they all see the same
  outage) adds a thundering herd of reconnects when it comes back.
- **Readiness checks what this pod needs to serve useful answers**, such as a connection to
  its database. When it fails, traffic goes to pods that can serve, or the Service has no
  endpoints and clients fail fast instead of hanging. When the dependency recovers, the pod
  becomes ready again by itself.
- **Startup** covers slow initialisation (warming a cache, running migrations) so that
  liveness doesn't kill a pod that's still starting.

### Probe mechanics

```yaml
readinessProbe:
  httpGet:
    path: /healthz/ready
    port: http            # a named container port
    scheme: HTTP
  periodSeconds: 5        # how often
  timeoutSeconds: 2       # how long one attempt may take (default 1)
  failureThreshold: 3     # consecutive failures before acting
  successThreshold: 1
```

An HTTP probe succeeds on any status from 200 to 399. Everything else, including a timeout,
is a failure. For an `HTTPS` scheme the kubelet doesn't verify the certificate, so a
self-signed one is fine.

`timeoutSeconds` defaults to **1 second**. On a loaded node, a Go service that's doing a
garbage collection or waiting on the CPU scheduler can miss that, and a liveness probe with
the default timeout and a low threshold restarts healthy pods. Set it explicitly, and make
it longer than the slowest response the endpoint can legitimately give. "Time to act" is
roughly `periodSeconds × failureThreshold`.

A readiness check that pings a database must bound its own wait. If the database stops
answering (not refusing: silently not answering), an unbounded ping blocks until the probe's
timeout fires, and the handler goroutine keeps waiting after the kubelet has given up. Derive
a context with a deadline shorter than the probe timeout from the request's context:

```go
func (s *server) ready(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 800*time.Millisecond)
	defer cancel()
	if err := s.store.PingContext(ctx); err != nil {
		http.Error(w, "store unavailable", http.StatusServiceUnavailable)
		return
	}
	fmt.Fprintln(w, "ok")
}
```

Return `503 Service Unavailable` for "not ready": it says "temporarily", which is what
readiness means.

### Keep probes cheap and quiet

Probes run every few seconds on every pod, forever. They should skip anything they don't
need: session loading (a database round trip, and a new session row per probe if the
middleware creates one), CSRF checks, and per-request access logs (two log lines every five
seconds per pod is noise that buries real requests and costs money in log storage). The
usual structure is a small outer router that answers the probe paths directly and hands
everything else to the full middleware stack.

### What happens when a pod is deleted

A rollout, a scale-down or a node drain all delete pods. For each one, two things start **at
the same time**:

1. The endpoints controller removes the pod from the Service's EndpointSlices, and every node
   then updates its forwarding rules. This takes a moment to propagate.
2. The kubelet runs the container's `preStop` hook (if any), then sends **`SIGTERM`** to the
   main process.

Then the kubelet waits up to `terminationGracePeriodSeconds` (default **30**), counted from
the start of termination, and sends **`SIGKILL`** to whatever is still running.

Because (1) and (2) race, a few new requests can still arrive just after `SIGTERM`. A server
that exits immediately refuses them, and the requests it was in the middle of serving are cut
off. A well-behaved server:

- stops accepting new connections,
- lets requests already in progress finish, up to a bound shorter than the grace period,
- closes its resources (database pool, files) and exits `0`.

Some teams add a `preStop` hook that sleeps a few seconds (Kubernetes has a built-in `sleep`
action for this, no shell needed) so endpoint removal propagates before `SIGTERM` arrives.

### Graceful shutdown in Go

`os/signal.NotifyContext` returns a context that's cancelled when a listed signal arrives.
`http.Server.Shutdown(ctx)` closes the listeners, closes idle connections, and waits for
active ones to finish, or for `ctx` to expire. The blocking `ListenAndServe` (or
`ListenAndServeTLS`) call returns `http.ErrServerClosed` as soon as `Shutdown` starts. That is
not a failure.

A sketch of the shape, for a different program:

```go
func main() {
	if err := serve(); err != nil {
		log.Print(err)
		os.Exit(1)
	}
}

func serve() error {
	srv := &http.Server{Addr: ":8080", Handler: routes()}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, os.Interrupt)
	defer stop()

	errc := make(chan error, 1)
	go func() { errc <- srv.ListenAndServe() }()

	select {
	case err := <-errc:
		return err // failed to start, or died on its own
	case <-ctx.Done():
	}

	drain, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	return srv.Shutdown(drain)
}
```

Details that matter:

- The drain context is a **new** context. The signal context is already cancelled; passing it
  to `Shutdown` would give the requests zero time.
- `serve` returns an error instead of calling `os.Exit` deep inside, so deferred cleanup
  (closing the database pool, flushing logs) runs. `os.Exit` skips defers.
- Keep the drain bound below `terminationGracePeriodSeconds`, or `SIGKILL` arrives first and
  the clean exit never happens.
- `Shutdown` doesn't wait for hijacked connections (WebSockets) or goroutines your handlers
  started; those need their own signal to stop.

### PID 1 and signals

The signal goes to PID 1 in the container. With an exec-form `ENTRYPOINT ["/app"]`, that's
your binary. With a shell-form entrypoint or a wrapper script, it's the shell, which by
default doesn't forward `SIGTERM`; your app never hears it, waits out the grace period, and is
killed. Also: the Linux kernel ignores signals sent to PID 1 that it has no handler for, so a
program that doesn't install a `SIGTERM` handler at all won't even die from the default
action; it sits there for 30 seconds until `SIGKILL`.

## Try it

A scratch server with a slow endpoint:

```go
mux.HandleFunc("GET /slow", func(w http.ResponseWriter, r *http.Request) {
	time.Sleep(5 * time.Second)
	fmt.Fprintln(w, "finished")
})
```

Run it once with a plain `log.Fatal(srv.ListenAndServe())` and once with the shutdown shape
above. Each time:

```bash
curl -s localhost:8080/slow & sleep 1; kill -TERM <pid>; wait
```

Without graceful shutdown, curl reports `Empty reply from server` (or the connection is
reset) and the process status is `143` (128 + 15). With it, curl prints `finished` and the
process exits `0`.

In a cluster, watch readiness do its job without restarting anything:

```bash
kubectl -n <ns> get pods -w                 # READY column, RESTARTS column
kubectl -n <ns> get endpointslices -w       # addresses appear and disappear
kubectl -n <ns> describe pod <pod>          # "Readiness probe failed: HTTP probe failed with statuscode: 503"
```

## Common mistakes

- **Every pod restarts during a database outage**: the liveness probe checks the database.
- **`Liveness probe failed: Get "https://10.42.0.7:4000/ping": context deadline exceeded
  (Client.Timeout exceeded while awaiting headers)`** on a busy node, restarts climbing: the
  default 1-second timeout.
- **`Readiness probe failed: Get "http://...": net/http: HTTP/1.x transport connection broken`**
  or `server gave HTTP response to HTTPS client`: the probe's `scheme` doesn't match what the
  app speaks.
- **Exit code 137 after every deploy** in `kubectl describe pod` (Last State: Terminated,
  Reason: Error): the app ignored `SIGTERM` or drained longer than the grace period, and was
  killed.
- **`Shutdown` returns immediately and requests are cut off**: it was given the already
  cancelled signal context.
- **The app logs `http: Server closed` at ERROR and exits 1** on every clean stop: it treats
  `http.ErrServerClosed` as a failure.
- **Logs full of `GET /readyz`**: probes go through the request logger.

## AWS ↔ GCP

Probes and termination behave identically on EKS, GKE and k3d: they're kubelet features.
What differs is what sits in front:

- An **AWS Load Balancer Controller** target group, or a **GKE Ingress / Gateway** backend
  service, runs its *own* health checks against the pods (with NEG or IP targets). Point them
  at the readiness path, and expect deregistration from the load balancer to lag pod
  termination by a few seconds, which is another reason for a `preStop` delay.
- GKE Autopilot and EKS Fargate cap `terminationGracePeriodSeconds` lower for some workload
  types and for Spot/preemptible nodes (which may give as little as 30 seconds, or less, of
  notice). Design the drain to fit.

## Check yourself

1. The database goes away for 40 seconds. What should happen to the web pods if liveness and
   readiness are right, and what happens if liveness checks the database?
2. Why does the readiness handler need its own timeout when the probe already has
   `timeoutSeconds`?
3. A pod gets `SIGTERM` while serving a 3-second request. Walk through what `Shutdown` does.
   What changes if the drain timeout were 1 second?
4. Why is `ListenAndServe` returning an error after `Shutdown` not a failure, and how do you
   tell the two apart?
5. Why might a pod still receive new requests after `SIGTERM`, and what's a common
   mitigation?
6. Your Dockerfile ends `ENTRYPOINT ./start.sh`. What happens on every rollout?

<details>
<summary>Answers</summary>

1. Right: pods go NotReady, drop out of the Service, and come back Ready when the database
   returns; no restarts. Wrong: every pod's liveness fails, every pod restarts, possibly into
   CrashLoopBackOff, and they all reconnect at once when the database returns.
2. The probe's timeout only ends the kubelet's wait. Without a deadline in the handler, the
   handler goroutine and the database call keep waiting, piling up with every probe while the
   database hangs.
3. It closes the listener (no new connections), closes idle connections, then waits for the
   active request to finish, and returns `nil`. With a 1-second bound, it returns
   `context.DeadlineExceeded` while the request is still running; the process should then
   exit and the request is cut off.
4. After `Shutdown` starts, `ListenAndServe` returns `http.ErrServerClosed` immediately, by
   design. Check it with `errors.Is(err, http.ErrServerClosed)`; any other error is a real
   failure (port in use, bad certificate).
5. Endpoint removal and `SIGTERM` happen in parallel, and nodes and load balancers update
   their routing a moment later. Keep serving for a short while after the signal: a `preStop`
   sleep, or a delay before calling `Shutdown`.
6. `/bin/sh` is PID 1 and doesn't forward `SIGTERM`, so the app never starts a graceful
   shutdown; the kubelet waits the whole grace period and then `SIGKILL`s it (exit 137).
   (And in a distroless image there's no shell to run the script at all.)

</details>

## Further reading

- *Let's Go* (Alex Edwards): the app, and ch. 9 on `http.Server`; probes and shutdown are
  beyond the book.
- *Learning Go*, 2nd ed. (Jon Bodner): ch. 14 (the context: cancellation, deadlines,
  `context.WithTimeout`), ch. 12 (goroutines and channels, used to wait on the server).
- Go: [`http.Server.Shutdown`](https://pkg.go.dev/net/http#Server.Shutdown),
  [`signal.NotifyContext`](https://pkg.go.dev/os/signal#NotifyContext),
  [`sql.DB.PingContext`](https://pkg.go.dev/database/sql#DB.PingContext).
- Kubernetes docs: [Configure liveness, readiness and startup probes](https://kubernetes.io/docs/tasks/configure-pod-container/configure-liveness-readiness-startup-probes/),
  [Pod lifecycle: termination of pods](https://kubernetes.io/docs/concepts/workloads/pods/pod-lifecycle/#pod-termination),
  [Container lifecycle hooks](https://kubernetes.io/docs/concepts/containers/container-lifecycle-hooks/)
  (including the `sleep` action).
- This course: [07 Kubernetes in production](../../07-kubernetes-production/) for disruption
  budgets and rollouts.
