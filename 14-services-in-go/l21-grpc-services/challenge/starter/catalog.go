// Package catalog implements catalog.v1.CatalogService (proto/catalog/v1/catalog.proto).
//
// Keep the exported names and signatures below: verify.sh builds its tests against them.
// Everything else (more files, types, interceptors) is up to you.
package catalog

import (
	"errors"
	"time"

	"google.golang.org/grpc"

	catalogv1 "example.com/catalog/gen/catalog/v1"
	pricingv1 "example.com/catalog/gen/pricing/v1"
)

// Config is everything the server needs.
type Config struct {
	// Products is the catalogue. Their Price fields are ignored: prices come from Pricing.
	Products []*catalogv1.Product
	// Pricing is a client for the downstream pricing service.
	Pricing pricingv1.PricingServiceClient
	// Tokens maps each accepted bearer token to the caller's name.
	Tokens map[string]string
	// DownstreamTimeout caps each call to Pricing. 0 means 2s.
	DownstreamTimeout time.Duration
}

// NewServer returns a gRPC server with catalog.v1.CatalogService and the standard health
// service (grpc.health.v1.Health) registered, and with its interceptors installed. The
// caller starts it with Serve(listener) and stops it with Stop or GracefulStop.
func NewServer(cfg Config) (*grpc.Server, error) {
	if cfg.Pricing == nil {
		return nil, errors.New("catalog: Config.Pricing is required")
	}
	// TODO: everything. An empty server answers every RPC with UNIMPLEMENTED.
	return grpc.NewServer(), nil
}
