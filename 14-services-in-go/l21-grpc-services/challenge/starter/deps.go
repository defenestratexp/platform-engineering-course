package catalog

// The challenge ships its third-party modules in vendor/ so it builds offline, and
// `go mod vendor` keeps only the packages something imports. These blank imports keep
// the packages verify.sh's tests use (and the ones you are likely to need) in vendor/.
// Leave this file alone.
import (
	_ "google.golang.org/genproto/googleapis/rpc/errdetails"
	_ "google.golang.org/grpc/codes"
	_ "google.golang.org/grpc/credentials/insecure"
	_ "google.golang.org/grpc/health"
	_ "google.golang.org/grpc/health/grpc_health_v1"
	_ "google.golang.org/grpc/keepalive"
	_ "google.golang.org/grpc/metadata"
	_ "google.golang.org/grpc/reflection"
	_ "google.golang.org/grpc/status"
	_ "google.golang.org/grpc/test/bufconn"
	_ "google.golang.org/protobuf/types/known/timestamppb"
)
