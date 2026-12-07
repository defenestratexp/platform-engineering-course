// Package hygiene finds waste in cloud accounts: disks attached to nothing, snapshots
// nobody has needed for months, and buckets without the labels that say who owns them.
//
// This file is the contract. It defines the two narrow interfaces the reporter talks to
// (an AWS-style API and a GCP-style API, shaped like the real ones) and the types the
// report returns. Do not edit it: verify.sh puts the original back before grading.
// Your code goes in report.go and any other files you add.
package hygiene

import (
	"context"
	"fmt"
	"time"
)

// ---------------------------------------------------------------- AWS style ----
// Token pagination like EC2 DescribeVolumes / DescribeSnapshots: pass the NextToken you got
// back; a nil (or empty) NextToken in the output means there are no more pages. A page may
// be empty and still have a NextToken. The server picks the page size.

// AWSVolume is an EBS-style block volume.
type AWSVolume struct {
	VolumeID         string
	AvailabilityZone string
	State            string // "available" means attached to nothing; "in-use" means attached
	SizeGiB          int32
	Tags             map[string]string
}

// AWSSnapshot is a volume snapshot.
type AWSSnapshot struct {
	SnapshotID string
	VolumeID   string
	StartTime  time.Time // when the snapshot was taken
	VolumeSize int32     // GiB
}

// AWSBucket is an S3-style bucket.
type AWSBucket struct {
	Name string
}

type DescribeVolumesInput struct {
	NextToken  *string
	MaxResults *int32
}

type DescribeVolumesOutput struct {
	Volumes   []AWSVolume
	NextToken *string
}

type DescribeSnapshotsInput struct {
	NextToken  *string
	MaxResults *int32
}

type DescribeSnapshotsOutput struct {
	Snapshots []AWSSnapshot
	NextToken *string
}

// AWSAPI is the slice of AWS the reporter needs.
type AWSAPI interface {
	DescribeVolumes(ctx context.Context, in *DescribeVolumesInput) (*DescribeVolumesOutput, error)
	DescribeSnapshots(ctx context.Context, in *DescribeSnapshotsInput) (*DescribeSnapshotsOutput, error)
	ListBuckets(ctx context.Context) ([]AWSBucket, error)
	// GetBucketTagging returns the bucket's tags. Like S3, a bucket with no tags at all is
	// reported as an *AWSError with Code "NoSuchTagSet", not as an empty map.
	GetBucketTagging(ctx context.Context, bucket string) (map[string]string, error)
}

// AWSError is how the AWS-style API reports a failed call.
type AWSError struct {
	Code       string // e.g. "Throttling", "RequestLimitExceeded", "AccessDenied", "NoSuchTagSet"
	Message    string
	StatusCode int // HTTP status
}

func (e *AWSError) Error() string {
	return fmt.Sprintf("aws: %s (%d): %s", e.Code, e.StatusCode, e.Message)
}

// ---------------------------------------------------------------- GCP style ----
// Page-token pagination like the Compute Engine and Cloud Storage JSON APIs: pass the
// NextPageToken you got back as PageToken; an empty NextPageToken means there are no more
// pages. The server picks the page size.

// GCPDisk is a Compute Engine-style persistent disk.
type GCPDisk struct {
	Name   string
	Zone   string // a full resource URL, e.g. https://www.googleapis.com/compute/v1/projects/p/zones/us-central1-a
	SizeGb int64
	Users  []string // instances using the disk; empty means attached to nothing
	Labels map[string]string
}

// GCPSnapshot is a disk snapshot.
type GCPSnapshot struct {
	Name              string
	DiskSizeGb        int64
	CreationTimestamp string // RFC 3339 text, e.g. "2026-03-14T09:26:53.589-07:00"
}

// GCPBucket is a Cloud Storage-style bucket.
type GCPBucket struct {
	Name   string
	Labels map[string]string
}

// ListRequest is used by every GCP-style list call.
type ListRequest struct {
	Project    string
	PageToken  string
	MaxResults int64
}

type DiskList struct {
	Items         []GCPDisk
	NextPageToken string
}

type SnapshotList struct {
	Items         []GCPSnapshot
	NextPageToken string
}

type BucketList struct {
	Items         []GCPBucket
	NextPageToken string
}

// GCPAPI is the slice of GCP the reporter needs. ListDisks covers every zone in the project.
type GCPAPI interface {
	ListDisks(ctx context.Context, req *ListRequest) (*DiskList, error)
	ListSnapshots(ctx context.Context, req *ListRequest) (*SnapshotList, error)
	ListBuckets(ctx context.Context, req *ListRequest) (*BucketList, error)
}

// GCPError is how the GCP-style API reports a failed call (like googleapi.Error).
type GCPError struct {
	Code    int    // HTTP status
	Reason  string // e.g. "rateLimitExceeded", "userRateLimitExceeded", "forbidden", "notFound"
	Message string
}

func (e *GCPError) Error() string {
	return fmt.Sprintf("gcp: %d %s: %s", e.Code, e.Reason, e.Message)
}

// ---------------------------------------------------------------- the report ----

// Finding is one piece of waste.
type Finding struct {
	Cloud   string   `json:"cloud"`             // "aws" or "gcp"
	Kind    string   `json:"kind"`              // "unattached_disk", "old_snapshot" or "unlabeled_bucket"
	ID      string   `json:"id"`                // see the challenge README for the format per cloud and kind
	SizeGB  int64    `json:"size_gb"`           // 0 for buckets
	Missing []string `json:"missing,omitempty"` // unlabeled_bucket only: missing label keys, sorted
}

// Options controls a report. Zero values mean the defaults in the challenge README.
type Options struct {
	GCPProject     string        // required when a GCP API is given
	Now            time.Time     // zero: time.Now()
	SnapshotMaxAge time.Duration // zero: 30 days
	RequiredLabels []string      // label keys every bucket must have, with a non-empty value
	MaxAttempts    int           // per API call, including the first; zero: 5
	BaseDelay      time.Duration // first backoff delay; zero: 100ms
	MaxDelay       time.Duration // largest backoff delay; zero: 5s
}
