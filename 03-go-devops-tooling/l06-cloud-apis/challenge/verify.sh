#!/usr/bin/env bash
# Grades the hygiene reporter in work/. Everything runs on a temporary copy, offline:
#   1. the original cloud.go from starter/ is put back (the contract is not yours to change)
#   2. gofmt, go vet
#   3. extra tests, written below, are added as an external test package (hygiene_test).
#      They drive Report against fake AWS-style and GCP-style APIs that paginate (including
#      empty pages), throttle, refuse, and count every call. No real cloud is involved.
#   4. go test must pass (with the race detector when cgo is available)
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
export GOTOOLCHAIN=local GOPROXY=off GOFLAGS=-mod=mod

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cp -R "$W/." "$T/"
cp "$DRILL_DIR/starter/cloud.go" "$T/cloud.go"
cd "$T"
show() { sed 's/^/    /' "$1" | head -n 30 >&2; }

info "go build, gofmt, go vet"
go build ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "the module does not build (with the original cloud.go)."; }
unformatted=$(gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')"
go vet ./... >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }

cat > "$T/zz_verify_test.go" <<'GO'
package hygiene_test

import (
	"context"
	"errors"
	"fmt"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"

	"example.com/hygiene"
)

var zzNow = time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)

// zzPager hands out opaque page tokens and remembers where each one starts.
type zzPager struct {
	op     string
	size   int
	seq    int
	starts map[string]int
	empty  map[int]bool // page numbers (0-based) that come back empty but with a token
}

func (p *zzPager) page(n int, token string) (start, end int, pageNo int, next string, err error) {
	if p.starts == nil {
		p.starts = map[string]int{"": 0}
	}
	start, ok := p.starts[token]
	if !ok {
		return 0, 0, 0, "", fmt.Errorf("unknown page token %q", token)
	}
	pageNo = start // the page number is encoded as the start index * 1000 + empties below
	if start < 0 {
		// an empty page: -(its start+1)
		first := -start - 1
		p.seq++
		next = fmt.Sprintf("%s-%d-%x", p.op, p.seq, first*7919+p.seq)
		p.starts[next] = first
		return first, first, -1, next, nil
	}
	end = min(start+p.size, n)
	if end < n {
		p.seq++
		next = fmt.Sprintf("%s-%d-%x", p.op, p.seq, end*7919+p.seq)
		if p.empty[end] {
			p.starts[next] = -end - 1
		} else {
			p.starts[next] = end
		}
	}
	return start, end, start, next, nil
}

type zzCounter struct {
	mu       sync.Mutex
	calls    map[string]int // attempts per op@start
	served   map[string]int // successful responses per op@start
	throttle map[string]int // remaining throttles per op@start
	always   map[string]error
}

func newCounter() *zzCounter {
	return &zzCounter{calls: map[string]int{}, served: map[string]int{}, throttle: map[string]int{}, always: map[string]error{}}
}

// gate records an attempt and decides whether to fail it.
func (c *zzCounter) gate(op, key string, throttleErr error) error {
	c.calls[key]++
	if err, ok := c.always[op]; ok {
		return err
	}
	if c.throttle[key] > 0 {
		c.throttle[key]--
		return throttleErr
	}
	return nil
}

func (c *zzCounter) totalCalls(prefix string) int {
	c.mu.Lock()
	defer c.mu.Unlock()
	n := 0
	for k, v := range c.calls {
		if strings.HasPrefix(k, prefix) {
			n += v
		}
	}
	return n
}

// ---------------------------------------------------------------- fake AWS ----

type zzAWS struct {
	*zzCounter
	volumes   []hygiene.AWSVolume
	snapshots []hygiene.AWSSnapshot
	buckets   []hygiene.AWSBucket
	tags      map[string]map[string]string
	vp, sp    zzPager
}

func ptr[T any](v T) *T { return &v }

var zzThrottle = &hygiene.AWSError{Code: "Throttling", Message: "Rate exceeded", StatusCode: 400}

func (f *zzAWS) DescribeVolumes(ctx context.Context, in *hygiene.DescribeVolumesInput) (*hygiene.DescribeVolumesOutput, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	tok := ""
	if in != nil && in.NextToken != nil {
		tok = *in.NextToken
	}
	st, ok := f.vp.starts[tok]
	if f.vp.starts == nil {
		st, ok = 0, tok == ""
	}
	if !ok {
		return nil, &hygiene.AWSError{Code: "InvalidParameterValue", Message: "bad NextToken " + tok, StatusCode: 400}
	}
	key := fmt.Sprintf("DescribeVolumes@%d", st)
	if err := f.gate("DescribeVolumes", key, zzThrottle); err != nil {
		return nil, err
	}
	s, e, _, next, err := f.vp.page(len(f.volumes), tok)
	if err != nil {
		return nil, err
	}
	f.served[key]++
	out := &hygiene.DescribeVolumesOutput{Volumes: append([]hygiene.AWSVolume(nil), f.volumes[s:e]...)}
	if next != "" {
		out.NextToken = ptr(next)
	}
	return out, nil
}

func (f *zzAWS) DescribeSnapshots(ctx context.Context, in *hygiene.DescribeSnapshotsInput) (*hygiene.DescribeSnapshotsOutput, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	tok := ""
	if in != nil && in.NextToken != nil {
		tok = *in.NextToken
	}
	st, ok := f.sp.starts[tok]
	if f.sp.starts == nil {
		st, ok = 0, tok == ""
	}
	if !ok {
		return nil, &hygiene.AWSError{Code: "InvalidParameterValue", Message: "bad NextToken " + tok, StatusCode: 400}
	}
	key := fmt.Sprintf("DescribeSnapshots@%d", st)
	if err := f.gate("DescribeSnapshots", key, &hygiene.AWSError{Code: "RequestLimitExceeded", Message: "Request limit exceeded.", StatusCode: 503}); err != nil {
		return nil, err
	}
	s, e, _, next, err := f.sp.page(len(f.snapshots), tok)
	if err != nil {
		return nil, err
	}
	f.served[key]++
	out := &hygiene.DescribeSnapshotsOutput{Snapshots: append([]hygiene.AWSSnapshot(nil), f.snapshots[s:e]...)}
	if next != "" {
		out.NextToken = ptr(next)
	}
	return out, nil
}

func (f *zzAWS) ListBuckets(ctx context.Context) ([]hygiene.AWSBucket, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if err := f.gate("ListBuckets", "ListBuckets@0", zzThrottle); err != nil {
		return nil, err
	}
	f.served["ListBuckets@0"]++
	return append([]hygiene.AWSBucket(nil), f.buckets...), nil
}

func (f *zzAWS) GetBucketTagging(ctx context.Context, bucket string) (map[string]string, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	key := "GetBucketTagging@" + bucket
	if err := f.gate("GetBucketTagging", key, &hygiene.AWSError{Code: "SlowDown", Message: "Please reduce your request rate.", StatusCode: 503}); err != nil {
		return nil, err
	}
	t, ok := f.tags[bucket]
	if !ok {
		return nil, &hygiene.AWSError{Code: "NoSuchBucket", Message: bucket, StatusCode: 404}
	}
	f.served[key]++
	if t == nil {
		return nil, &hygiene.AWSError{Code: "NoSuchTagSet", Message: "The TagSet does not exist", StatusCode: 404}
	}
	cp := map[string]string{}
	for k, v := range t {
		cp[k] = v
	}
	return cp, nil
}

// ---------------------------------------------------------------- fake GCP ----

type zzGCP struct {
	*zzCounter
	project       string
	disks         []hygiene.GCPDisk
	snapshots     []hygiene.GCPSnapshot
	buckets       []hygiene.GCPBucket
	dp, sp, bp    zzPager
	throttleError map[string]error
}

func gcpList[T any](f *zzGCP, op string, p *zzPager, items []T, req *hygiene.ListRequest) ([]T, string, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if req == nil || req.Project != f.project {
		return nil, "", &hygiene.GCPError{Code: 404, Reason: "notFound", Message: "project not found"}
	}
	st, ok := p.starts[req.PageToken]
	if p.starts == nil {
		st, ok = 0, req.PageToken == ""
	}
	if !ok {
		return nil, "", &hygiene.GCPError{Code: 400, Reason: "invalid", Message: "Invalid value for pageToken"}
	}
	key := fmt.Sprintf("%s@%d", op, st)
	terr := f.throttleError[op]
	if terr == nil {
		terr = &hygiene.GCPError{Code: 429, Reason: "rateLimitExceeded", Message: "Quota exceeded"}
	}
	if err := f.gate(op, key, terr); err != nil {
		return nil, "", err
	}
	s, e, _, next, err := p.page(len(items), req.PageToken)
	if err != nil {
		return nil, "", err
	}
	f.served[key]++
	return append([]T(nil), items[s:e]...), next, nil
}

func (f *zzGCP) ListDisks(ctx context.Context, req *hygiene.ListRequest) (*hygiene.DiskList, error) {
	items, next, err := gcpList(f, "ListDisks", &f.dp, f.disks, req)
	if err != nil {
		return nil, err
	}
	return &hygiene.DiskList{Items: items, NextPageToken: next}, nil
}

func (f *zzGCP) ListSnapshots(ctx context.Context, req *hygiene.ListRequest) (*hygiene.SnapshotList, error) {
	items, next, err := gcpList(f, "ListSnapshots", &f.sp, f.snapshots, req)
	if err != nil {
		return nil, err
	}
	return &hygiene.SnapshotList{Items: items, NextPageToken: next}, nil
}

func (f *zzGCP) ListBuckets(ctx context.Context, req *hygiene.ListRequest) (*hygiene.BucketList, error) {
	items, next, err := gcpList(f, "ListBuckets", &f.bp, f.buckets, req)
	if err != nil {
		return nil, err
	}
	return &hygiene.BucketList{Items: items, NextPageToken: next}, nil
}

// ---------------------------------------------------------------- fixtures ----

const zone = "https://www.googleapis.com/compute/v1/projects/acme-prod/zones/"

func zzFakes() (*zzAWS, *zzGCP) {
	day := 24 * time.Hour
	a := &zzAWS{
		zzCounter: newCounter(),
		volumes: []hygiene.AWSVolume{
			{VolumeID: "vol-01", AvailabilityZone: "us-east-1a", State: "in-use", SizeGiB: 50},
			{VolumeID: "vol-02", AvailabilityZone: "us-east-1a", State: "available", SizeGiB: 100},
			{VolumeID: "vol-03", AvailabilityZone: "us-east-1b", State: "in-use", SizeGiB: 20},
			{VolumeID: "vol-04", AvailabilityZone: "us-east-1b", State: "available", SizeGiB: 8, Tags: map[string]string{"team": "data"}},
			{VolumeID: "vol-05", AvailabilityZone: "us-east-1c", State: "in-use", SizeGiB: 20},
			{VolumeID: "vol-06", AvailabilityZone: "us-east-1c", State: "in-use", SizeGiB: 1000},
			{VolumeID: "vol-07", AvailabilityZone: "us-east-1a", State: "available", SizeGiB: 500},
			{VolumeID: "vol-08", AvailabilityZone: "us-east-1a", State: "creating", SizeGiB: 10},
		},
		snapshots: []hygiene.AWSSnapshot{
			{SnapshotID: "snap-0a", VolumeID: "vol-01", StartTime: zzNow.Add(-100 * day), VolumeSize: 50},
			{SnapshotID: "snap-0b", VolumeID: "vol-01", StartTime: zzNow.Add(-5 * day), VolumeSize: 50},
			{SnapshotID: "snap-0c", VolumeID: "vol-03", StartTime: zzNow.Add(-31 * day), VolumeSize: 20},
			{SnapshotID: "snap-0d", VolumeID: "vol-03", StartTime: zzNow.Add(-30 * day), VolumeSize: 20},
			{SnapshotID: "snap-0e", VolumeID: "vol-gone", StartTime: zzNow.Add(-365 * day), VolumeSize: 1},
		},
		buckets: []hygiene.AWSBucket{{Name: "logs-prod"}, {Name: "tmp-scratch"}, {Name: "data-lake"}, {Name: "ml-artifacts"}},
		tags: map[string]map[string]string{
			"logs-prod":    {"owner": "sre", "team": "platform", "cost-center": "42"},
			"tmp-scratch":  nil, // NoSuchTagSet
			"data-lake":    {"owner": "", "Team": "data"},
			"ml-artifacts": {"team": "ml"},
		},
		vp: zzPager{op: "v", size: 3},
		sp: zzPager{op: "s", size: 2, empty: map[int]bool{2: true}},
	}
	g := &zzGCP{
		zzCounter: newCounter(),
		project:   "acme-prod",
		disks: []hygiene.GCPDisk{
			{Name: "disk-a", Zone: zone + "us-central1-a", SizeGb: 200},
			{Name: "disk-b", Zone: zone + "us-central1-a", SizeGb: 100, Users: []string{"projects/acme-prod/zones/us-central1-a/instances/web-1"}},
			{Name: "disk-c", Zone: zone + "europe-west1-b", SizeGb: 10, Users: nil},
			{Name: "disk-a", Zone: zone + "europe-west1-b", SizeGb: 30, Users: []string{}},
			{Name: "disk-e", Zone: zone + "europe-west1-b", SizeGb: 75, Users: []string{"projects/acme-prod/zones/europe-west1-b/instances/db-1"}},
		},
		snapshots: []hygiene.GCPSnapshot{
			{Name: "nightly-2026-08-01", DiskSizeGb: 200, CreationTimestamp: "2026-08-01T10:00:00.000-07:00"},
			{Name: "nightly-2026-11-30", DiskSizeGb: 200, CreationTimestamp: "2026-11-30T23:15:42.118-08:00"},
			{Name: "pre-upgrade", DiskSizeGb: 75, CreationTimestamp: "2026-10-31T23:59:59Z"},
			{Name: "edge-30d", DiskSizeGb: 5, CreationTimestamp: "2026-11-01T00:00:00Z"},
		},
		buckets: []hygiene.GCPBucket{
			{Name: "acme-prod-assets", Labels: map[string]string{"team": "web", "owner": "frontend"}},
			{Name: "acme-prod-tmp"},
			{Name: "acme-prod-backups", Labels: map[string]string{"owner": "sre"}},
		},
		dp: zzPager{op: "d", size: 2},
		sp: zzPager{op: "gs", size: 3},
		bp: zzPager{op: "b", size: 1, empty: map[int]bool{1: true}},
		throttleError: map[string]error{
			"ListDisks": &hygiene.GCPError{Code: 403, Reason: "rateLimitExceeded", Message: "Rate Limit Exceeded"},
		},
	}
	return a, g
}

func zzOpts() hygiene.Options {
	return hygiene.Options{
		GCPProject:     "acme-prod",
		Now:            zzNow,
		SnapshotMaxAge: 30 * 24 * time.Hour,
		RequiredLabels: []string{"team", "owner"},
		MaxAttempts:    4,
		BaseDelay:      2 * time.Millisecond,
		MaxDelay:       20 * time.Millisecond,
	}
}

var zzWant = []hygiene.Finding{
	{Cloud: "aws", Kind: "old_snapshot", ID: "snap-0a", SizeGB: 50},
	{Cloud: "aws", Kind: "old_snapshot", ID: "snap-0c", SizeGB: 20},
	{Cloud: "aws", Kind: "old_snapshot", ID: "snap-0e", SizeGB: 1},
	{Cloud: "aws", Kind: "unattached_disk", ID: "vol-02", SizeGB: 100},
	{Cloud: "aws", Kind: "unattached_disk", ID: "vol-04", SizeGB: 8},
	{Cloud: "aws", Kind: "unattached_disk", ID: "vol-07", SizeGB: 500},
	{Cloud: "aws", Kind: "unlabeled_bucket", ID: "data-lake", Missing: []string{"owner", "team"}},
	{Cloud: "aws", Kind: "unlabeled_bucket", ID: "ml-artifacts", Missing: []string{"owner"}},
	{Cloud: "aws", Kind: "unlabeled_bucket", ID: "tmp-scratch", Missing: []string{"owner", "team"}},
	{Cloud: "gcp", Kind: "old_snapshot", ID: "nightly-2026-08-01", SizeGB: 200},
	{Cloud: "gcp", Kind: "old_snapshot", ID: "pre-upgrade", SizeGB: 75},
	{Cloud: "gcp", Kind: "unattached_disk", ID: "europe-west1-b/disk-a", SizeGB: 30},
	{Cloud: "gcp", Kind: "unattached_disk", ID: "europe-west1-b/disk-c", SizeGB: 10},
	{Cloud: "gcp", Kind: "unattached_disk", ID: "us-central1-a/disk-a", SizeGB: 200},
	{Cloud: "gcp", Kind: "unlabeled_bucket", ID: "acme-prod-backups", Missing: []string{"team"}},
	{Cloud: "gcp", Kind: "unlabeled_bucket", ID: "acme-prod-tmp", Missing: []string{"owner", "team"}},
}

func zzOnly(cloud string) []hygiene.Finding {
	var out []hygiene.Finding
	for _, f := range zzWant {
		if f.Cloud == cloud {
			out = append(out, f)
		}
	}
	return out
}

func zzDiff(t *testing.T, got, want []hygiene.Finding) {
	t.Helper()
	norm := func(fs []hygiene.Finding) []string {
		var s []string
		for _, f := range fs {
			s = append(s, fmt.Sprintf("%s %s %s size=%d missing=%v", f.Cloud, f.Kind, f.ID, f.SizeGB, f.Missing))
		}
		return s
	}
	g, w := norm(got), norm(want)
	if !reflect.DeepEqual(g, w) {
		t.Fatalf("findings differ (want them sorted by cloud, kind, id).\n got:\n    %s\n want:\n    %s", strings.Join(g, "\n    "), strings.Join(w, "\n    "))
	}
}

func zzServedOnce(t *testing.T, c *zzCounter, what string) {
	t.Helper()
	c.mu.Lock()
	defer c.mu.Unlock()
	for k, n := range c.served {
		if n != 1 {
			t.Errorf("%s: %s was fetched successfully %d times; fetch each page once", what, k, n)
		}
	}
}

// ---------------------------------------------------------------- tests ----

func TestZZFullReport(t *testing.T) {
	a, g := zzFakes()
	a.throttle["DescribeVolumes@0"] = 2
	a.throttle["DescribeSnapshots@4"] = 1
	a.throttle["GetBucketTagging@data-lake"] = 3
	a.throttle["ListBuckets@0"] = 1
	g.throttle["ListDisks@2"] = 2
	g.throttle["ListSnapshots@0"] = 1
	g.throttle["ListBuckets@2"] = 1

	got, err := hygiene.Report(context.Background(), a, g, zzOpts())
	if err != nil {
		t.Fatalf("Report returned an error with throttling that clears within MaxAttempts: %v", err)
	}
	zzDiff(t, got, zzWant)

	wantAWS := map[string]int{"DescribeVolumes@0": 3, "DescribeSnapshots@4": 2, "GetBucketTagging@data-lake": 4, "ListBuckets@0": 2}
	wantGCP := map[string]int{"ListDisks@2": 3, "ListSnapshots@0": 2, "ListBuckets@2": 2}
	for k, n := range wantAWS {
		if a.calls[k] != n {
			t.Errorf("aws %s: %d attempts, want %d (throttled %d times, then retried until it worked)", k, a.calls[k], n, n-1)
		}
	}
	for k, n := range wantGCP {
		if g.calls[k] != n {
			t.Errorf("gcp %s: %d attempts, want %d (throttled %d times, then retried until it worked)", k, g.calls[k], n, n-1)
		}
	}
	zzServedOnce(t, a.zzCounter, "aws")
	zzServedOnce(t, g.zzCounter, "gcp")
	if n := a.totalCalls("DescribeSnapshots@"); n != 5 {
		t.Errorf("aws DescribeSnapshots: %d calls for 4 pages (one of them empty, with a NextToken) plus 1 throttle; want 5. An empty page is not the end: only a nil or empty NextToken is.", n)
	}
	if n := g.totalCalls("ListBuckets@"); n != 5 {
		t.Errorf("gcp ListBuckets: %d calls for 4 pages (one of them empty, with a NextPageToken) plus 1 throttle; want 5", n)
	}
}

func TestZZEachCloudAlone(t *testing.T) {
	a, g := zzFakes()
	got, err := hygiene.Report(context.Background(), a, nil, zzOpts())
	if err != nil {
		t.Fatalf("Report(aws only): %v", err)
	}
	zzDiff(t, got, zzOnly("aws"))
	got, err = hygiene.Report(context.Background(), nil, g, zzOpts())
	if err != nil {
		t.Fatalf("Report(gcp only): %v", err)
	}
	zzDiff(t, got, zzOnly("gcp"))
	got, err = hygiene.Report(context.Background(), nil, nil, zzOpts())
	if err != nil || len(got) != 0 {
		t.Fatalf("Report(nil, nil) = %v, %v; want no findings and no error", got, err)
	}
	o := zzOpts()
	o.GCPProject = ""
	if _, err := hygiene.Report(context.Background(), nil, g, o); err == nil {
		t.Fatalf("Report with a GCP API but no GCPProject returned no error")
	}
}

func TestZZNoRequiredLabels(t *testing.T) {
	a, g := zzFakes()
	o := zzOpts()
	o.RequiredLabels = nil
	got, err := hygiene.Report(context.Background(), a, g, o)
	if err != nil {
		t.Fatalf("Report: %v", err)
	}
	for _, f := range got {
		if f.Kind == "unlabeled_bucket" {
			t.Fatalf("with no RequiredLabels no bucket is unlabeled, got %+v", f)
		}
	}
}

func TestZZDefaults(t *testing.T) {
	a, _ := zzFakes()
	o := zzOpts()
	o.SnapshotMaxAge = 0 // default 30 days
	got, err := hygiene.Report(context.Background(), a, nil, o)
	if err != nil {
		t.Fatalf("Report: %v", err)
	}
	zzDiff(t, got, zzOnly("aws"))
}

func TestZZGivesUpAfterMaxAttempts(t *testing.T) {
	a, _ := zzFakes()
	a.always["DescribeVolumes"] = zzThrottle
	o := zzOpts()
	o.BaseDelay, o.MaxDelay = 20*time.Millisecond, time.Second
	start := time.Now()
	_, err := hygiene.Report(context.Background(), a, nil, o)
	el := time.Since(start)
	if err == nil {
		t.Fatalf("Report returned no error although DescribeVolumes always throttles")
	}
	var ae *hygiene.AWSError
	if !errors.As(err, &ae) || ae.Code != "Throttling" {
		t.Fatalf("the error must wrap the last *hygiene.AWSError (errors.As), got %T: %v", err, err)
	}
	if n := a.totalCalls("DescribeVolumes@"); n != 4 {
		t.Fatalf("DescribeVolumes was called %d times with MaxAttempts 4; want exactly 4", n)
	}
	// waits of at least 10ms, 20ms and 40ms (half of 20, 40, 80)
	if el < 65*time.Millisecond {
		t.Fatalf("4 attempts with BaseDelay 20ms took only %v; back off exponentially between attempts (each wait between half and all of min(MaxDelay, BaseDelay*2^(n-1)))", el)
	}
	if el > 2*time.Second {
		t.Fatalf("4 attempts with BaseDelay 20ms took %v; waits should be about 20, 40 and 80ms", el)
	}
}

func TestZZDoesNotRetryPermanentErrors(t *testing.T) {
	a, g := zzFakes()
	a.always["DescribeSnapshots"] = &hygiene.AWSError{Code: "AccessDenied", Message: "not authorized to perform ec2:DescribeSnapshots", StatusCode: 403}
	_, err := hygiene.Report(context.Background(), a, nil, zzOpts())
	var ae *hygiene.AWSError
	if err == nil || !errors.As(err, &ae) || ae.Code != "AccessDenied" {
		t.Fatalf("AccessDenied: want an error wrapping the *hygiene.AWSError, got %v", err)
	}
	if n := a.totalCalls("DescribeSnapshots@"); n != 1 {
		t.Fatalf("AccessDenied was retried: %d calls, want 1. Retrying a permission error only adds load.", n)
	}
	g.always["ListSnapshots"] = &hygiene.GCPError{Code: 403, Reason: "forbidden", Message: "Required 'compute.snapshots.list' permission"}
	_, err = hygiene.Report(context.Background(), nil, g, zzOpts())
	var ge *hygiene.GCPError
	if err == nil || !errors.As(err, &ge) || ge.Reason != "forbidden" {
		t.Fatalf("GCP 403 forbidden: want an error wrapping the *hygiene.GCPError, got %v", err)
	}
	if n := g.totalCalls("ListSnapshots@"); n != 1 {
		t.Fatalf("GCP 403 forbidden was retried: %d calls, want 1 (only a 403 whose Reason is a rate limit is retryable)", n)
	}
}

func TestZZRetriesServerErrors(t *testing.T) {
	a, g := zzFakes()
	g.throttleError["ListSnapshots"] = &hygiene.GCPError{Code: 503, Reason: "backendError", Message: "try again"}
	g.throttle["ListSnapshots@0"] = 2
	a.throttle["DescribeVolumes@3"] = 1
	got, err := hygiene.Report(context.Background(), a, g, zzOpts())
	if err != nil {
		t.Fatalf("a 503 that clears on retry should not fail the report: %v", err)
	}
	zzDiff(t, got, zzWant)
}

func TestZZHonoursContext(t *testing.T) {
	a, _ := zzFakes()
	a.always["DescribeVolumes"] = zzThrottle
	o := zzOpts()
	o.MaxAttempts, o.BaseDelay, o.MaxDelay = 10, 2*time.Second, 10*time.Second
	ctx, cancel := context.WithCancel(context.Background())
	time.AfterFunc(100*time.Millisecond, cancel)
	start := time.Now()
	_, err := hygiene.Report(ctx, a, nil, o)
	if el := time.Since(start); el > time.Second {
		t.Fatalf("Report took %v after its context was cancelled at 100ms; the backoff wait must also watch ctx.Done()", el)
	}
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("after cancellation the error must wrap context.Canceled (errors.Is), got %v", err)
	}
}

func TestZZBadTimestamp(t *testing.T) {
	_, g := zzFakes()
	g.snapshots = append(g.snapshots, hygiene.GCPSnapshot{Name: "weird", DiskSizeGb: 1, CreationTimestamp: "last tuesday"})
	if _, err := hygiene.Report(context.Background(), nil, g, zzOpts()); err == nil {
		t.Fatalf("a snapshot whose CreationTimestamp isn't RFC 3339 must be an error, not silently skipped")
	}
}
GO

race=-race
cc=$(go env CC); cc=${cc%% *}
if [ "$(go env CGO_ENABLED)" != 1 ] || ! command -v "${cc:-gcc}" >/dev/null 2>&1; then
    race=""; info "race detector unavailable (it needs cgo and a C compiler); testing without -race"
fi
info "go test $race (your tests and the verify cases)"
if ! go test $race -count=1 -timeout 120s ./... >"$T/.out" 2>&1; then
    grep -E '^(\s+\S+\.go:[0-9]+:|--- FAIL|FAIL|panic|fatal error|\S+\.go:[0-9]+:[0-9]+:|WARNING: DATA RACE)' "$T/.out" | head -n 40 | sed 's/^/    /' >&2
    fail "go test fails."
fi

pass "the reporter pages through both clouds, retries only what is retryable, gives up and stops on time, and reports every finding."
