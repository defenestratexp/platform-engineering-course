# l24 challenge: a ledger whose history is the truth

**Type:** build to a contract. **Time:** about 4 hours. **Needs:** Go 1.25+ (gcc for `-race`).
Standard library only.

The payments team is replacing a `balances` table that nobody trusts (it was "fixed by hand"
three times last quarter, and no one can say what it was before) with an event-sourced
ledger. Each account is a stream of events. A read model answers the questions support and
finance ask. Transfers run as an orchestrated saga, because the destination account and the
outside clearing house can each fail after the money has left the source. The store
already holds accounts written by the previous release, in an older event schema.

You build the store, the aggregate, the upcaster, the projection and the saga.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go run ./cmd/demo # a small day at the bank, checked end to end (fails until you're done)
```

`work/` is a module, `example.com/ledger`:

| File | What it is |
|---|---|
| `events.go` | the contract: event types and schemas, the store's and read model's shapes, the errors. **Provided; don't change it** (verify.sh checks) |
| `store.go` | the event store: **your work** |
| `account.go` | the account aggregate and its command service: **your work** |
| `upcast.go` | schema 1 to schema 2: **your work** |
| `projection.go` | the read model: **your work** |
| `saga.go` | the orchestrator and the transfer saga: **your work** |
| `cmd/demo` | runs a scenario and compares the incremental read model with a replay |

Keep every exported name and signature in the files you work on; add anything else.
Everything must be safe for concurrent use.

## The contract

Every error below is tested with `errors.Is`, so wrap rather than replace
(`fmt.Errorf("%w: ...", ErrX)`; an error may wrap several).

### Store

- `Append(ctx, streamID, expectedVersion, events...)`: an empty `streamID`, no events, or
  an event with no `Type` or a `SchemaVersion` below 1: `ErrInvalid`. If the stream's
  current version (its number of events) isn't `expectedVersion`: `ErrConcurrency`, and
  nothing is appended. Otherwise the events are appended **atomically and contiguously**
  with versions `expectedVersion+1, +2, ...`, and the new version is returned.
- Every event also gets a `GlobalSeq`: 1, 2, 3, ... across the whole store, in append order,
  with no gaps. A concurrent `ReadAll` never sees a gap or half of an append.
- Events are stored exactly as given (type, schema version, data), and the store keeps its
  own copy of `Data`: a caller that reuses its buffer afterwards changes nothing.
- `Load(ctx, streamID, afterVersion)`: the stream's events with `Version > afterVersion`,
  oldest first. An unknown stream: no events, no error.
- `ReadAll(ctx, afterSeq, limit)`: events with `GlobalSeq > afterSeq`, in order, at most
  `limit` (`limit <= 0`: all).
- The store never changes a stored event, and doesn't upcast: it returns what was written.

### Upcast

`Upcast(e)` returns `e` at its type's `CurrentSchema` version, with every other field
(stream, version, global position, type) unchanged:

- `account.opened` v1 to v2: same owner, `currency` `"USD"` (every v1 account was in
  dollars).
- `money.deposited` and `money.withdrawn` v1 to v2: `amount_cents` is the v1 `amount` in
  cents, **rounded to the nearest cent**; no `op_id`.
- An event already at its current version comes back unchanged.
- An event type that isn't in `CurrentSchema` comes back unchanged, no error (a newer
  producer's type).
- A known type with a schema version below 1 or above its current version:
  `ErrUnknownSchema`.

### Account and Service

`LoadAccount(ctx, store, id)` folds the (upcast) stream: `ErrNotFound` if it is empty.
`Version` is the version of the stream's last event; `Status` is `open` after
`account.opened` and `closed` after `account.closed`.

Commands write events at the current schema version, using the load / decide /
append-with-expected-version cycle. **On `ErrConcurrency` a command reloads and decides
again** (at least 50 times before giving up with an error wrapping `ErrConcurrency`), so
callers only see conflicts under absurd contention.

- `Open(ctx, id, owner, currency)`: empty `id` or `owner`, or a currency that isn't three
  upper-case letters: `ErrInvalid`. The account exists already (including a concurrent
  `Open` that won): `ErrExists`.
- `Deposit` / `Withdraw(ctx, id, cents, opID)`, checked in this order:
  1. `cents <= 0`: `ErrInvalid`.
  2. No such account: `ErrNotFound`.
  3. `opID` is non-empty and already in the account's stream (from any deposit or
     withdrawal): success, nothing appended. It already happened.
  4. The account is closed: `ErrClosed`.
  5. A withdrawal of more than the balance: `ErrInsufficientFunds`. A balance never goes
     below zero, however many withdrawals race.
- `Close(ctx, id)`: no such account: `ErrNotFound`. Already closed: success, nothing
  appended. Balance not zero: `ErrInvalid`.

### Projection

`Apply(e)` takes stored events (any schema version). Events of one stream arrive in version
order but may be **redelivered**; events of different streams **interleave arbitrarily**,
and `Apply` may be called from several goroutines at once (one per partition).

- An event whose version is at or below the last one applied for its stream: a duplicate,
  ignored, `nil`.
- An event whose version is more than one above the last applied for its stream:
  `ErrOutOfOrder`, and the read model doesn't change.
- Otherwise upcast it (an error from `Upcast` is returned, nothing changes) and apply it.
  An event type the projection doesn't know only moves that account's `Version` on.

`ReadModel()` returns a **copy** (changing it changes nothing inside the projection), with
non-nil maps even when empty:

- `Accounts[id]`: owner, currency, status, balance, the version of the last event applied,
  and how many `money.deposited` and `money.withdrawn` events were applied.
- `TotalsByCurrency[c]`: the sum of the balances of every account in currency `c` (open or
  closed).
- `ByOwner[owner]`: the IDs of that owner's accounts, sorted.

`Rebuild(ctx, store)` builds the read model from nothing by replaying the whole store, and
doesn't change the store. For the same store it returns the same read model as a
projection fed incrementally, however the deliveries were interleaved.

### Saga

`NewOrchestrator(n)`: each compensation is tried up to `n` times (below 1 means 1).
`Run(ctx, sagaID, steps)`:

- An empty `sagaID`: `ErrInvalid`.
- Runs the actions in order. If they all succeed, the saga is `completed` and `Run` returns
  `nil`.
- If an action fails (or `ctx` is already done before it starts), the compensations of the
  steps **that completed** run, **newest first**; the failing step's own compensation does
  not run, and steps with a nil `Compensate` are skipped. Compensations get a context that
  is **not cancelled** even if `ctx` was.
  - All compensations succeed: the saga is `compensated`, and `Run` returns an error
    wrapping `ErrSagaFailed` **and** the action's error.
  - A compensation fails `n` times: stop there (earlier steps are not compensated). The
    saga is `failed` and `Run` returns an error wrapping `ErrCompensationFailed`.
- A saga ID that has finished is not run again: `Run` returns `nil` for `completed`, an
  error wrapping `ErrSagaFailed` for `compensated`, and one wrapping
  `ErrCompensationFailed` for `failed`, without calling any step. A saga ID that is running
  right now: `ErrConcurrency`.
- `Status(id)`: `running`, `completed`, `compensated`, `failed`, or `""` if never run.

`Transfer(ctx, o, svc, clr, transferID, from, to, cents)`: empty IDs, `from == to` or
`cents <= 0`: `ErrInvalid`. Otherwise it runs a saga (its ID derived from `transferID`)
that withdraws from `from`, deposits to `to`, then calls `clr.Settle`. A failure at any step
leaves both balances as they were before, and the error wraps `ErrSagaFailed` and the cause
(`ErrInsufficientFunds`, `ErrClosed`, ...). Running the same `transferID` twice never moves
money twice.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS (about 15 seconds)
```

`verify.sh` checks that `events.go` is unchanged, builds, checks gofmt and go vet, then
adds its own tests as an external package and runs everything with `-race`. The tests use
the exported API only: 50 concurrent appends at the same version, writers that retry,
readers looking for gaps, awkward decimal amounts through the upcaster, concurrent
withdrawals and opens, a projection fed from four partitions on four goroutines with late
duplicates, compared with `Rebuild` and with every aggregate, and every saga failure path
(including a cancelled request and a compensation that never succeeds).

And you can explain, without notes, why one global checkpoint is wrong for a partitioned
feed, and why a compensated saga ID must not be run again.

## Rules

- No AI assistance. The tutorial, `go doc` and the references in the tutorial's Further
  reading are yours.
- Write your own tests first; the starter has none. Note in `MY-NOTES.md` one bug your
  tests found and one only `verify.sh` found.
- Don't edit `verify.sh`, `starter/` or `events.go`.
