# l05 challenge: the inventory service that hangs on Mondays

**Type:** break/fix, diagnosis first. **Time:** 90-120 minutes.

## The ticket

> **INV-902: inventory service degrades under weekday load, needs a restart every few days**
>
> - `go_goroutines` for the inventory pods climbs all day, a few hundred an hour, and never
>   comes down. Memory follows it. Restarts "fix" it.
> - Several times a week, under the Monday morning mix (lots of transfers while the finance
>   dashboard polls `/report`), `/transfer` and `/report` **stop answering entirely**. CPU
>   drops to almost nothing. `/lookup` and the health check keep working, so the pod is
>   never restarted automatically.
> - The request counters on `/stats` are lower than the load balancer's numbers, and the
>   gap grows with traffic.
>
> We've attached nothing useful: the pods were restarted before anyone took a dump. Please
> find the causes, fix them, and write down how you found them.

The service is in `work/`: the `inventory` package (`inventory.go`, `http.go`), a server in
`cmd/inventory`, and a load generator in `cmd/load` that sends the production request mix.

## Setup and reproducing

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go build -o inventory ./cmd/inventory
./inventory &                                 # serves 127.0.0.1:8080, pprof at /debug/pprof/
curl -s localhost:8080/debug/goroutines       # the goroutine count
go run ./cmd/load -d 10s                      # 16 clients, the Monday mix, for 10 seconds
```

The load generator prints each route's responses (and requests that got **no answer**) and
the server's goroutine count before and after. `cmd/inventory` turns on block and mutex
profiling at startup.

**Diagnose before you fix.** Capture evidence while the problem is happening, with the
tools from the tutorial:

```bash
curl -s 'localhost:8080/debug/pprof/goroutine?debug=1' | head -n 60   # counts per stack
curl -s 'localhost:8080/debug/pprof/goroutine?debug=2' > dump.txt     # every goroutine
go tool pprof -top 'http://localhost:8080/debug/pprof/mutex'
curl -o trace.out 'localhost:8080/debug/pprof/trace?seconds=5' && go tool trace trace.out
kill -QUIT $!                                                          # last resort: dump and exit
```

Take one dump before a load run and one after (or during a hang), and compare them.

## Done when

- Under the production mix, every request gets an answer: no hangs, however long the load
  runs.
- The goroutine count comes back to where it was once the load stops.
- `go test -race ./...` is clean, and `/stats` counts every request.
- The API behaves as documented on `Handler` (status codes, JSON bodies, the 50ms lookup
  timeout), total stock is conserved, and the audit log matches the number of successful
  transfers.
- Exported names and signatures are unchanged. Standard library only.
- `gofmt -l .` lists nothing and `go vet ./...` is clean.
- `../verify.sh` exits 0. It needs the race detector (cgo and a C compiler); without them it
  exits 2.

`verify.sh` adds hidden tests and runs them with `-race`. One checks the API contract. The
other starts the service in-process, reads `/debug/goroutines`, runs **16 clients sending
the production mix for 3 seconds**, and fails if any request gets no answer within 3 seconds
(a deadlock), if the stock total or the audit count don't add up, if `/stats` lost updates,
or if `/debug/goroutines` hasn't come back to its starting value (plus a small margin) 3
seconds after the load ends.

## Rules

- No AI assistance. The tutorial, `go doc runtime/pprof`, `go doc net/http/pprof` and the
  Diagnostics page on go.dev are your references.
- **Evidence first.** For each of the three problems, `MY-NOTES.md` must contain the
  evidence you collected (the relevant lines of a dump, profile or race report) **before**
  the fix, and what in that evidence pointed you at the cause.
- Fix the causes, not the symptoms: no recovering from panics, no restarting goroutines, no
  removing endpoints, no lock timeouts.
- Don't edit `verify.sh`, `starter/`, or `inventory_test.go`.
