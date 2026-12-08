// Command catalogctl is a small client for trying the catalog by hand:
//
//	catalogctl get p-007
//	catalogctl -timeout 300ms get p-007
//	catalogctl list tools
//	catalogctl health [service]
//	catalogctl -token '' get p-007      # no credentials
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"os"
	"time"

	"google.golang.org/genproto/googleapis/rpc/errdetails"
	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/health/grpc_health_v1"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"

	catalogv1 "example.com/catalog/gen/catalog/v1"
)

func main() {
	addr := flag.String("addr", "127.0.0.1:9090", "catalog address")
	token := flag.String("token", "dev-token", "bearer token ('' sends none)")
	timeout := flag.Duration("timeout", 5*time.Second, "deadline for the call (0 = none)")
	reqID := flag.String("request-id", "", "x-request-id to send")
	flag.Parse()
	if flag.NArg() < 1 {
		fmt.Fprintln(os.Stderr, "usage: catalogctl [flags] get <id> | list <category> | health [service]")
		os.Exit(2)
	}
	conn, err := grpc.NewClient(*addr, grpc.WithTransportCredentials(insecure.NewCredentials()))
	if err != nil {
		log.Fatal(err)
	}
	defer conn.Close()

	ctx := context.Background()
	if *timeout > 0 {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, *timeout)
		defer cancel()
	}
	if *token != "" {
		ctx = metadata.AppendToOutgoingContext(ctx, "authorization", "Bearer "+*token)
	}
	if *reqID != "" {
		ctx = metadata.AppendToOutgoingContext(ctx, "x-request-id", *reqID)
	}
	c := catalogv1.NewCatalogServiceClient(conn)
	start := time.Now()
	switch flag.Arg(0) {
	case "get":
		var hdr metadata.MD
		res, err := c.GetProduct(ctx, &catalogv1.GetProductRequest{Id: flag.Arg(1)}, grpc.Header(&hdr))
		report(err, start)
		fmt.Printf("%v\nx-request-id: %v\n", res.GetProduct(), hdr.Get("x-request-id"))
	case "list":
		stream, err := c.ListProducts(ctx, &catalogv1.ListProductsRequest{Category: flag.Arg(1)})
		report(err, start)
		for {
			msg, err := stream.Recv()
			if errors.Is(err, io.EOF) {
				break
			}
			report(err, start)
			fmt.Println(msg.GetProduct())
		}
	case "health":
		res, err := grpc_health_v1.NewHealthClient(conn).Check(ctx, &grpc_health_v1.HealthCheckRequest{Service: flag.Arg(1)})
		report(err, start)
		fmt.Println(res.GetStatus())
	default:
		log.Fatalf("unknown command %q", flag.Arg(0))
	}
	fmt.Printf("(%s)\n", time.Since(start).Round(time.Millisecond))
}

// report prints a gRPC error the way a client should read one: code, message, details.
func report(err error, start time.Time) {
	if err == nil {
		return
	}
	st := status.Convert(err)
	fmt.Printf("error after %s: code=%s message=%q\n", time.Since(start).Round(time.Millisecond), st.Code(), st.Message())
	for _, d := range st.Details() {
		if br, ok := d.(*errdetails.BadRequest); ok {
			for _, v := range br.GetFieldViolations() {
				fmt.Printf("  field %s: %s\n", v.GetField(), v.GetDescription())
			}
		} else {
			fmt.Printf("  detail: %v\n", d)
		}
	}
	os.Exit(1)
}
