// Command catalog runs your CatalogService on a TCP port, with a small demo catalogue,
// calling the pricing service at -pricing.
package main

import (
	"flag"
	"fmt"
	"log"
	"net"
	"time"

	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/protobuf/types/known/timestamppb"

	"example.com/catalog"
	catalogv1 "example.com/catalog/gen/catalog/v1"
	pricingv1 "example.com/catalog/gen/pricing/v1"
)

func main() {
	addr := flag.String("addr", "127.0.0.1:9090", "listen address")
	pricingAddr := flag.String("pricing", "127.0.0.1:9091", "pricing service address")
	timeout := flag.Duration("downstream-timeout", 2*time.Second, "cap on each pricing call")
	flag.Parse()

	conn, err := grpc.NewClient(*pricingAddr, grpc.WithTransportCredentials(insecure.NewCredentials()))
	if err != nil {
		log.Fatal(err)
	}
	defer conn.Close()

	var products []*catalogv1.Product
	for i := 1; i <= 30; i++ {
		cat := []string{"tools", "garden", "kitchen"}[i%3]
		products = append(products, &catalogv1.Product{
			Id: fmt.Sprintf("p-%03d", i), Name: fmt.Sprintf("%s item %d", cat, i),
			Category: cat, UpdatedAt: timestamppb.New(time.Date(2026, 1, i%28+1, 9, 0, 0, 0, time.UTC)),
		})
	}
	srv, err := catalog.NewServer(catalog.Config{
		Products:          products,
		Pricing:           pricingv1.NewPricingServiceClient(conn),
		Tokens:            map[string]string{"dev-token": "developer"},
		DownstreamTimeout: *timeout,
	})
	if err != nil {
		log.Fatal(err)
	}
	lis, err := net.Listen("tcp", *addr)
	if err != nil {
		log.Fatal(err)
	}
	log.Printf("catalog on %s (token: dev-token), pricing at %s", *addr, *pricingAddr)
	log.Fatal(srv.Serve(lis))
}
