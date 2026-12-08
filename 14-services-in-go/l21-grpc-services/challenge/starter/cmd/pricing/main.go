// Command pricing is a fake pricing service for trying the catalog by hand. Prices are
// made up from the product id; ids ending in 9 have no price (NOT_FOUND), and -slow makes
// every answer take that long, so you can watch deadlines propagate.
package main

import (
	"context"
	"flag"
	"log"
	"net"
	"strconv"
	"strings"
	"time"

	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"

	pricingv1 "example.com/catalog/gen/pricing/v1"
)

type fake struct {
	pricingv1.UnimplementedPricingServiceServer
	slow time.Duration
}

func (f fake) GetPrice(ctx context.Context, req *pricingv1.GetPriceRequest) (*pricingv1.GetPriceResponse, error) {
	md, _ := metadata.FromIncomingContext(ctx)
	dl, ok := ctx.Deadline()
	left := "none"
	if ok {
		left = time.Until(dl).Round(time.Millisecond).String()
	}
	log.Printf("GetPrice %s x-request-id=%v deadline-in=%s", req.GetProductId(), md.Get("x-request-id"), left)
	select {
	case <-time.After(f.slow):
	case <-ctx.Done():
		log.Printf("GetPrice %s: caller gave up (%v)", req.GetProductId(), ctx.Err())
		return nil, status.FromContextError(ctx.Err()).Err()
	}
	if strings.HasSuffix(req.GetProductId(), "9") {
		return nil, status.Errorf(codes.NotFound, "no price for %s", req.GetProductId())
	}
	n, _ := strconv.Atoi(strings.TrimPrefix(req.GetProductId(), "p-"))
	return &pricingv1.GetPriceResponse{Price: &pricingv1.Money{CurrencyCode: "EUR", Units: int64(n%50 + 1), Nanos: 990_000_000}}, nil
}

func main() {
	addr := flag.String("addr", "127.0.0.1:9091", "listen address")
	slow := flag.Duration("slow", 0, "delay before every answer")
	flag.Parse()
	lis, err := net.Listen("tcp", *addr)
	if err != nil {
		log.Fatal(err)
	}
	s := grpc.NewServer()
	pricingv1.RegisterPricingServiceServer(s, fake{slow: *slow})
	log.Printf("fake pricing on %s (slow=%s)", *addr, *slow)
	log.Fatal(s.Serve(lis))
}
