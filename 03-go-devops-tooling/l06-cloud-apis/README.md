# l06 Calling cloud APIs from Go: AWS and Google Cloud side by side

By the end you can set up AWS SDK for Go v2 and Google Cloud Go clients, explain where they
get credentials, region and project from, page through large result sets, read their
errors, rely on (and tune) their built-in retries, wait for long-running operations, and
hide all of it behind small interfaces so your tool can be tested without a cloud account.

## Why it matters on a platform team

Terraform creates most infrastructure, but a lot of day-to-day platform work is small Go
programs that *read* the cloud: inventory and cost reports, cleanup jobs, drift checks,
quota monitors, the backend of an internal portal. They run against hundreds of projects
or accounts, so they hit pagination, throttling and partial failures on every run. And
they must be testable without real credentials, or nobody will dare change them.

## Concepts

### A cloud is an API

Everything you can click in a console is an HTTP (or gRPC) API underneath. It helps to
split it in two:

- **Management plane** (also called control plane): create, change, list and delete
  resources. "List my disks", "create a bucket". Uniform-ish across services, versioned,
  rate limited per account or project.
- **Data plane**: whatever the resource itself speaks. Reading an object from a bucket,
  querying a database. Different for every service.

The SDKs are **generated** from machine-readable API descriptions (Smithy models for AWS,
protobuf and discovery documents for Google). That is why they look repetitive, why every
field is a pointer or a getter, and why the package docs on pkg.go.dev are often the
fastest reference.

### Clients and configuration

**AWS SDK for Go v2** builds one shared `aws.Config`, then cheap per-service clients from
it:

```go
cfg, err := config.LoadDefaultConfig(ctx, config.WithRegion("us-east-1"))
if err != nil {
	return err
}
ec2Client := ec2.NewFromConfig(cfg) // safe for concurrent use; create once, reuse
s3Client := s3.NewFromConfig(cfg)
```

**Google Cloud** has one module per service (`cloud.google.com/go/storage`,
`cloud.google.com/go/compute/apiv1`, ...). Each client is created on its own, holds
connections, and must be closed:

```go
gcs, err := storage.NewClient(ctx) // options: option.WithCredentialsFile, option.WithEndpoint...
if err != nil {
	return err
}
defer gcs.Close()
```

### Where credentials come from

Neither SDK wants you to pass keys in code. Both search a **chain** of sources and use the
first that works.

| | AWS default credential chain (roughly in order) | Google Application Default Credentials (ADC) |
|---|---|---|
| 1 | environment: `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN` | `GOOGLE_APPLICATION_CREDENTIALS` pointing at a credentials file |
| 2 | shared config and credentials files (`~/.aws/config`, profiles via `AWS_PROFILE`, SSO, assume-role) | the file `gcloud auth application-default login` writes |
| 3 | web identity token (`AWS_WEB_IDENTITY_TOKEN_FILE`: EKS IRSA) and container credentials (ECS, EKS Pod Identity) | the metadata server (GCE, Cloud Run, GKE with Workload Identity) |
| 4 | EC2 instance metadata (IMDS) | |

The rule on a platform team: **on a laptop, a human identity is fine; anywhere else, the
workload's own identity** (IRSA or Pod Identity on EKS, Workload Identity on GKE), with no
long-lived key files at all. A tool that only works because someone's personal credentials
happen to be on the build agent is a security finding and an outage waiting for that
person to leave.

When a chain finds nothing, the error says so. With every AWS source disabled you get
something like `get credentials: failed to refresh cached credentials, no EC2 IMDS role
found`; with a bad `GOOGLE_APPLICATION_CREDENTIALS` you get `open /path: no such file or
directory`.

### Regions and projects

- AWS clients are **regional**. The region comes from `config.WithRegion`, `AWS_REGION`, or
  the profile. A report "for the account" means one client per region you care about, and
  global-looking services (S3 bucket listing, IAM) have their own rules.
- Google calls take a **project** (and often a zone or region) in each request. Resource
  fields such as a disk's `zone` are often full URLs
  (`https://www.googleapis.com/compute/v1/projects/p/zones/us-central1-a`); take
  `path.Base` when you want the short name.

### Pagination: paginators and iterators

List calls return a page at a time. **The server picks the page size**; the size you ask
for is a hint. You keep calling with the token you got back until there is none.

AWS returns `NextToken`; the SDK wraps the loop in a **paginator**:

```go
p := ec2.NewDescribeVolumesPaginator(client, &ec2.DescribeVolumesInput{
	Filters: []types.Filter{{Name: aws.String("status"), Values: []string{"available"}}},
})
for p.HasMorePages() {
	page, err := p.NextPage(ctx)
	if err != nil {
		return nil, err
	}
	for _, v := range page.Volumes {
		ids = append(ids, aws.ToString(v.VolumeId)) // fields are pointers: use aws.ToString / aws.ToInt32
	}
}
```

Google returns `nextPageToken`; the Go clients wrap it in an **iterator** that fetches pages
behind the scenes and ends with the sentinel error `iterator.Done`:

```go
it := gcs.Buckets(ctx, project)
for {
	b, err := it.Next()
	if errors.Is(err, iterator.Done) {
		break // the normal end, not a failure
	}
	if err != nil {
		return err
	}
	fmt.Println(b.Name, b.Labels)
}
```

Two traps when you page by hand (or with a raw REST call):

- **An empty page is not the end.** AWS in particular can return zero items *and* a
  `NextToken`, for example when a filter matched nothing in that chunk. Stop only when the
  token is missing.
- **A failure in the middle** leaves you with half a list. Decide on purpose whether a
  partial report is acceptable; usually it isn't.

### Errors

Both SDKs return ordinary Go errors that wrap a typed API error, so use `errors.As`:

```go
var ae smithy.APIError // AWS: github.com/aws/smithy-go
if errors.As(err, &ae) {
	log.Printf("code=%s message=%s", ae.ErrorCode(), ae.ErrorMessage()) // e.g. AccessDenied, Throttling
}

var ge *googleapi.Error // Google REST/JSON clients: google.golang.org/api/googleapi
if errors.As(err, &ge) {
	log.Printf("http=%d message=%s", ge.Code, ge.Message)
}
```

Google's gRPC-based clients report `codes.PermissionDenied`, `codes.ResourceExhausted` and
so on; `status.Code(err)` from `google.golang.org/grpc/status` reads them, and
`github.com/googleapis/gax-go/v2/apierror` gives the richer details. Two cloud quirks worth
knowing: S3 reports "this bucket has no tags" as an error (`NoSuchTagSet`), not as an
empty set; and Google sometimes reports rate limiting as **HTTP 403** with reason
`rateLimitExceeded` rather than 429.

### Retries and backoff are built in

Throttling is normal at scale. Both SDKs already retry transient failures with
**exponential backoff and jitter**: wait a little, then twice as long, and so on, up to a
cap, with randomness so a thousand clients don't retry in lockstep (l07 goes deeper).

- AWS's **standard** retryer makes 3 attempts by default, retries throttling, 5xx and
  network errors, and keeps a client-side retry quota so a failing dependency can't make
  every call retry. Tune it with `config.WithRetryMaxAttempts(5)` or a custom retryer; the
  **adaptive** mode (`config.WithRetryMode(aws.RetryModeAdaptive)`) also rate-limits the
  client when it sees throttling.
- Google's generated clients retry idempotent calls on transient codes (such as
  `UNAVAILABLE`) by default, configurable per call with `gax.WithRetry`. The storage client
  has its own policy: it retries idempotent operations by default and lets you change it
  with `Retryer(storage.WithBackoff(...), storage.WithPolicy(...))`.

Consequences for your code:

- **Don't stack retry loops.** Three attempts in the SDK times three in your code times
  three in the CI job is 27 calls per failure, aimed at a service that is already
  struggling. Tune the SDK, or turn its retries down and own the policy in one place.
- **Only retry what can succeed.** Throttling and 5xx, yes. `AccessDenied`,
  `InvalidParameterValue`, a missing resource: never; retrying only adds load and delay.
- **Every call takes a `context.Context`.** Give the whole run a deadline so a throttled
  API can't stretch a five-minute job into an hour, and so Ctrl-C (via
  `signal.NotifyContext`) stops it.

### Long-running operations

Creating or deleting things is often **accepted** immediately and **finished** later.
Reading the resource right after "create" returns half-filled fields; deleting a project's
resources and immediately recreating them collides.

- AWS: **waiters**, e.g. `ec2.NewVolumeAvailableWaiter(client).Wait(ctx, input, 5*time.Minute)`.
- Google: calls return an **operation**; `op.Wait(ctx)` polls until it's done.

### Wrap the SDK behind a small interface

A tool that calls `*ec2.Client` directly can only be tested against AWS. Instead, declare
the few methods you use as an interface **in your own package**, where it is consumed:

```go
// volumeLister is the one method this tool needs. *ec2.Client satisfies it, and so does
// a ten-line fake in a test. (The SDK ships the same idea as ec2.DescribeVolumesAPIClient.)
type volumeLister interface {
	DescribeVolumes(ctx context.Context, in *ec2.DescribeVolumesInput, opts ...func(*ec2.Options)) (*ec2.DescribeVolumesOutput, error)
}

func unattached(ctx context.Context, api volumeLister) ([]string, error) { /* the paginator loop */ }
```

Production passes the real client; tests pass a fake that serves pages, throttles, or
fails exactly when you want. Keep the interfaces small (one to three methods), shaped
around what your tool does, not around the whole SDK. For Google iterators, which are
concrete types, the usual seam is one level up: an interface with a method like
`ListBuckets(ctx, project) ([]Bucket, error)`, implemented by a thin adapter that runs the
iterator.

## AWS ↔ GCP

| Idea | AWS SDK for Go v2 | Google Cloud Go |
|---|---|---|
| shared setup | `config.LoadDefaultConfig` → `aws.Config` | per-service `NewClient(ctx, opts...)`, `Close()` |
| credentials | default credential chain; IRSA / Pod Identity on EKS | ADC; Workload Identity on GKE |
| scope | region per client | project (and zone/region) per request |
| pagination | `NextToken`, `NewXxxPaginator` | `nextPageToken`, iterators ending in `iterator.Done` |
| API errors | `smithy.APIError` (`ErrorCode()`) | `*googleapi.Error`, gRPC `status.Code`, `apierror` |
| retries | standard/adaptive retryer, `WithRetryMaxAttempts` | `gax.WithRetry` call options; storage `Retryer` |
| long-running work | waiters | operations, `op.Wait(ctx)` |
| fakes | `ec2.DescribeVolumesAPIClient`-style interfaces | your own small interface over an adapter |

## Try it

A paginating function and a fake, no cloud account needed (the first `go mod tidy`
downloads the EC2 module, so it needs network):

```bash
mkdir -p /tmp/sdktry && cd /tmp/sdktry && go mod init example.com/sdktry
cat > main.go <<'GO'
package main

import (
	"context"
	"fmt"
	"log"

	"github.com/aws/aws-sdk-go-v2/aws"
	"github.com/aws/aws-sdk-go-v2/config"
	"github.com/aws/aws-sdk-go-v2/service/ec2"
	"github.com/aws/aws-sdk-go-v2/service/ec2/types"
)

type volumeLister interface {
	DescribeVolumes(ctx context.Context, in *ec2.DescribeVolumesInput, opts ...func(*ec2.Options)) (*ec2.DescribeVolumesOutput, error)
}

func unattached(ctx context.Context, api volumeLister) ([]string, error) {
	var ids []string
	p := ec2.NewDescribeVolumesPaginator(api, &ec2.DescribeVolumesInput{
		Filters: []types.Filter{{Name: aws.String("status"), Values: []string{"available"}}},
	})
	for p.HasMorePages() {
		page, err := p.NextPage(ctx)
		if err != nil {
			return nil, err
		}
		for _, v := range page.Volumes {
			ids = append(ids, fmt.Sprintf("%s %dGiB", aws.ToString(v.VolumeId), aws.ToInt32(v.Size)))
		}
	}
	return ids, nil
}

func main() {
	ctx := context.Background()
	cfg, err := config.LoadDefaultConfig(ctx, config.WithRegion("us-east-1"), config.WithRetryMaxAttempts(5))
	if err != nil {
		log.Fatal(err)
	}
	ids, err := unattached(ctx, ec2.NewFromConfig(cfg))
	if err != nil {
		log.Fatal(err)
	}
	for _, id := range ids {
		fmt.Println(id)
	}
}
GO
cat > main_test.go <<'GO'
package main

import (
	"context"
	"testing"

	"github.com/aws/aws-sdk-go-v2/aws"
	"github.com/aws/aws-sdk-go-v2/service/ec2"
	"github.com/aws/aws-sdk-go-v2/service/ec2/types"
)

type fakeEC2 struct{ calls int }

func (f *fakeEC2) DescribeVolumes(ctx context.Context, in *ec2.DescribeVolumesInput, _ ...func(*ec2.Options)) (*ec2.DescribeVolumesOutput, error) {
	f.calls++
	if in.NextToken == nil {
		return &ec2.DescribeVolumesOutput{
			Volumes:   []types.Volume{{VolumeId: aws.String("vol-1"), Size: aws.Int32(100)}},
			NextToken: aws.String("page-2"),
		}, nil
	}
	return &ec2.DescribeVolumesOutput{Volumes: []types.Volume{{VolumeId: aws.String("vol-2"), Size: aws.Int32(8)}}}, nil
}

func TestUnattached(t *testing.T) {
	f := &fakeEC2{}
	ids, err := unattached(context.Background(), f)
	if err != nil || len(ids) != 2 || f.calls != 2 {
		t.Fatalf("got %v, %v after %d calls", ids, err, f.calls)
	}
}
GO
go mod tidy
go test -v .
```

Expect `--- PASS: TestUnattached`. Then:

1. Make the fake's first page return **no volumes** but still a `NextToken`. The paginator
   handles it; write down why a hand-written `for len(page.Volumes) > 0` loop wouldn't.
2. Make the fake return `&smithy.GenericAPIError{Code: "AccessDenied", Message: "no"}`
   (import `github.com/aws/smithy-go`) and print `ErrorCode()` via `errors.As`.
3. Run the real thing with every credential source switched off and read the error:
   `AWS_EC2_METADATA_DISABLED=true AWS_CONFIG_FILE=/dev/null AWS_SHARED_CREDENTIALS_FILE=/dev/null go run .`
4. If you have an AWS account with read access, run `go run .` with your normal profile.
   `DescribeVolumes` is a free, read-only call. Try `AWS_REGION=eu-west-1` too, and notice
   that the region in code (`WithRegion`) wins.

`rm -rf /tmp/sdktry` when done. The Google side looks like this (`go get
cloud.google.com/go/compute/apiv1 cloud.google.com/go/storage` first); it lists unattached
disks across all zones:

```go
disks, err := compute.NewDisksRESTClient(ctx) // cloud.google.com/go/compute/apiv1
if err != nil {
	log.Fatal(err)
}
defer disks.Close()
it := disks.AggregatedList(ctx, &computepb.AggregatedListDisksRequest{
	Project:    project,
	MaxResults: proto.Uint32(500), // a page size hint; the iterator fetches pages for you
})
for {
	pair, err := it.Next() // pair.Key is "zones/us-central1-a"
	if errors.Is(err, iterator.Done) {
		break
	}
	if err != nil {
		log.Fatal(err)
	}
	for _, d := range pair.Value.GetDisks() {
		if len(d.GetUsers()) > 0 {
			continue // attached to an instance
		}
		fmt.Printf("%s/%s %dGB\n", path.Base(d.GetZone()), d.GetName(), d.GetSizeGb())
	}
}
```

## Common mistakes

- **Stopping at an empty page**, or at the first page: reports that silently miss most of
  the account.
- **Treating `iterator.Done` as an error** (or forgetting to check for it and looping
  forever on it).
- **Retrying everything**, including `AccessDenied` and validation errors; or adding a
  retry loop on top of the SDK's, multiplying load during an incident.
- **No deadline on the run**: a throttled API turns a cron job into an all-day job.
- **Long-lived keys in CI** instead of workload identity; or a tool that silently uses
  whatever human credentials are lying around.
- **Ignoring region/project scope**: the report covers `us-east-1` only, and nobody notices.
- **Reading a resource right after creating it** without a waiter or `op.Wait`.
- **Dereferencing SDK pointer fields** without the `aws.ToString` style helpers or the
  generated getters (`d.GetName()`): a nil pointer panic on the one resource missing a field.
- **Mocking the whole SDK.** Interfaces with dozens of methods are painful to fake and
  couple the tests to SDK internals. Keep the seam small.

## Check yourself

1. Your tool works on your laptop and fails in CI with "failed to refresh cached
   credentials". What does that tell you, and what is the right fix?
2. A `DescribeSnapshots` page comes back with zero snapshots and a `NextToken`. What do you
   do?
3. Which of these should be retried: `Throttling`, `AccessDenied`, HTTP 503, Google 403
   `rateLimitExceeded`, Google 403 `forbidden`?
4. Why is it a bad idea to wrap your own three-attempt retry loop around an AWS call?
5. You create a disk and immediately read its status, which is `creating`. What did you
   skip?
6. Why define `volumeLister` in your package rather than accept `*ec2.Client`?

<details>
<summary>Answers</summary>

1. The default credential chain found no source in CI. Give the CI job its own identity
   (OIDC federation to an IAM role, IRSA, Workload Identity), not a copied personal key.
2. Ask for the next page with that token. Only a missing token ends the listing.
3. `Throttling`, 503 and Google 403 `rateLimitExceeded` are transient and retryable.
   `AccessDenied` and 403 `forbidden` are permanent; retrying them can't succeed.
4. The SDK already retries (3 attempts by default), so the attempts multiply: 3 × 3 = 9
   calls per failure, more if another layer retries too, aimed at a service that's
   already throttling you. Tune the SDK's retryer instead, or own the policy in exactly
   one place.
5. Waiting for the long-running operation: a waiter on AWS, `op.Wait(ctx)` on Google
   Cloud.
6. So tests can pass a fake that pages, throttles and fails on demand, without credentials
   or network, and so the code states exactly which API calls it depends on.

</details>

## Further reading

- *Go for DevOps* (John Doak, David Justice): ch. 15 (programming the cloud). The book's
  examples use Azure; the ideas (credential chains, management vs data plane,
  long-running operations, SDK clients) map directly onto AWS and Google Cloud.
- AWS SDK for Go v2 developer guide:
  [configuring the SDK](https://docs.aws.amazon.com/sdk-for-go/v2/developer-guide/configure-gosdk.html),
  [retries and timeouts](https://docs.aws.amazon.com/sdk-for-go/v2/developer-guide/configure-retries-timeouts.html),
  [using the SDK (paginators, waiters)](https://docs.aws.amazon.com/sdk-for-go/v2/developer-guide/use-services.html),
  [handling errors](https://docs.aws.amazon.com/sdk-for-go/v2/developer-guide/handle-errors.html).
- Google Cloud: [How Application Default Credentials works](https://cloud.google.com/docs/authentication/application-default-credentials),
  [Go client libraries](https://cloud.google.com/go/docs/reference),
  [iterator guidelines](https://github.com/googleapis/google-cloud-go/wiki/Iterator-Guidelines),
  [Cloud Storage retry strategy](https://cloud.google.com/storage/docs/retry-strategy).
- Package docs: [aws-sdk-go-v2/config](https://pkg.go.dev/github.com/aws/aws-sdk-go-v2/config),
  [aws/retry](https://pkg.go.dev/github.com/aws/aws-sdk-go-v2/aws/retry),
  [service/ec2](https://pkg.go.dev/github.com/aws/aws-sdk-go-v2/service/ec2),
  [smithy-go](https://pkg.go.dev/github.com/aws/smithy-go),
  [google.golang.org/api/iterator](https://pkg.go.dev/google.golang.org/api/iterator),
  [googleapi](https://pkg.go.dev/google.golang.org/api/googleapi),
  [cloud.google.com/go/storage](https://pkg.go.dev/cloud.google.com/go/storage).
