# l06 challenge: a cloud hygiene reporter, tested without a cloud

**Type:** build to a contract. **Time:** 90-120 minutes.

Finance wants a weekly list of waste across the AWS account and the GCP project: disks
attached to nothing, snapshots older than a month, and buckets without the `team` and
`owner` labels that say who pays for them. The last attempt was a script that read the
first page of every list call, crashed on the first throttling error, and could only be
tested by running it against production. Write the core as a Go package against two small
interfaces, so it can be tested offline against fakes.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go test ./...
```

`work/` is a module, `example.com/hygiene`, standard library only:

- `cloud.go` is the **contract**: the `AWSAPI` and `GCPAPI` interfaces (shaped like the
  EC2/S3 and Compute/Storage APIs), their types and error types, `Finding` and `Options`.
  Don't edit it; `verify.sh` puts the original back before grading.
- `report.go` has a stub `Report`. Your code goes there and in any files you add.

No cloud account and no SDK are needed. In production, thin adapters over the real SDKs
would implement the two interfaces; that part isn't graded.

## Contract

```go
func Report(ctx context.Context, aws AWSAPI, gcp GCPAPI, opts Options) ([]Finding, error)
```

Either API may be `nil`: skip that cloud. With both `nil`, return no findings and no error.
A non-nil `gcp` with an empty `opts.GCPProject` is an error.

### Defaults

| Option | Zero value means |
|---|---|
| `Now` | `time.Now()` |
| `SnapshotMaxAge` | 30 days |
| `RequiredLabels` | no label requirement: no `unlabeled_bucket` findings |
| `MaxAttempts` | 5 |
| `BaseDelay` | 100ms |
| `MaxDelay` | 5s |

### Findings

| Kind | AWS | GCP |
|---|---|---|
| `unattached_disk` | volume with `State == "available"`. `ID` = `VolumeID`, `SizeGB` = `SizeGiB` | disk with no `Users`. `ID` = `<zone>/<name>`, where `<zone>` is the last path segment of the `Zone` URL (`us-central1-a/disk-1`). `SizeGB` = `SizeGb` |
| `old_snapshot` | `Now` minus `StartTime` is **more than** `SnapshotMaxAge`. `ID` = `SnapshotID`, `SizeGB` = `VolumeSize` | same rule on `CreationTimestamp` (RFC 3339 text; one that doesn't parse is an error). `ID` = `Name`, `SizeGB` = `DiskSizeGb` |
| `unlabeled_bucket` | a key in `RequiredLabels` is missing from the bucket's tags or has an empty value (keys are case-sensitive). Tags come from `GetBucketTagging`; an `*AWSError` with `Code` `"NoSuchTagSet"` means "no tags", not a failure. `ID` = bucket name | same rule on `Labels`. `ID` = bucket name |

- `Cloud` is `"aws"` or `"gcp"`. For `unlabeled_bucket`, `Missing` lists the missing keys,
  sorted; `SizeGB` is 0. Other kinds leave `Missing` nil.
- Return findings sorted by `Cloud`, then `Kind`, then `ID`.

### Paging

- AWS: call again with the `NextToken` you got back until it is `nil` or empty.
- GCP: call again with `NextPageToken` as `PageToken` until it is empty.
- **A page can be empty and still have a token.** Fetch every page exactly once (a page
  you retried after a failure counts once, when it succeeds).

### Retries

Every API call can fail. Retry a call **only** when the error is transient:

- AWS (`*AWSError`): `Code` is `Throttling`, `ThrottlingException`, `RequestLimitExceeded`,
  `TooManyRequestsException` or `SlowDown`, or `StatusCode` is 500 or more.
- GCP (`*GCPError`): `Code` is 429 or 500 or more, or `Code` is 403 with `Reason`
  `rateLimitExceeded` or `userRateLimitExceeded`.

Make at most `MaxAttempts` attempts per call. Before attempt *n*+1, wait a random duration
between *d*/2 and *d*, where *d* = min(`MaxDelay`, `BaseDelay` × 2^(*n*-1)): about
`BaseDelay`, then twice that, and so on, with jitter.

- A non-retryable error, or a retryable one that persists after `MaxAttempts` attempts,
  ends the report: return a nil slice and an error that **wraps** the API error, so
  `errors.As(err, &awsErr)` / `errors.As(err, &gcpErr)` work. Say which call failed in the
  message.
- If `ctx` ends while you're waiting to retry, stop at once and return an error that wraps
  `ctx.Err()` (`errors.Is(err, context.Canceled)` must be true after a cancel).

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS (takes a few seconds)
```

`verify.sh` restores `cloud.go`, checks gofmt and go vet, then adds its own tests as an
external package and runs everything with `-race`. Its fakes serve data across several
pages (some empty), throttle specific pages a set number of times, return permanent
errors, and count every call; the tests check the exact findings, the number of attempts
per page, the backoff timing, and how fast a cancelled context stops the report.

## Rules

- No AI assistance. `go doc errors.As`, `go doc time.Parse`, `go doc math/rand/v2`,
  `go doc slices.SortFunc` and the tutorial are your references.
- Write your own fakes and tests in `work/` first (the starter has none). The race
  detector runs on them too. Note in `MY-NOTES.md` which case your tests didn't cover
  and verify did.
- Don't edit `verify.sh`, `starter/`, or `cloud.go`.
