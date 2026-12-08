// inventory holds stock: POST /reserve {"order_id": "...", "item": "sku"}.
// Every SKU has unlimited stock in this exercise; the work is simulated with a sleep.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"log"
	"log/slog"
	"math/rand/v2"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"example.com/orders/internal/logging"
	"example.com/orders/internal/tracing"
)

var logger *slog.Logger

func main() {
	addr := flag.String("addr", "127.0.0.1:8082", "listen address")
	flag.Parse()

	logger = logging.New("inventory")
	shutdownTracing, err := tracing.Init("inventory")
	if err != nil {
		logger.Error("tracing init failed", "err", err)
		os.Exit(1)
	}

	mux := http.NewServeMux()
	mux.Handle("POST /reserve", tracing.Middleware("/reserve", http.HandlerFunc(handleReserve)))
	run(*addr, mux)
	shutdownTracing()
}

func handleReserve(w http.ResponseWriter, r *http.Request) {
	var req struct {
		OrderID string `json:"order_id"`
		Item    string `json:"item"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		http.Error(w, "bad request", http.StatusBadRequest)
		return
	}
	if span := tracing.SpanFromContext(r.Context()); span != nil {
		span.SetAttr("shop.item", req.Item)
	}
	time.Sleep(time.Duration(5+rand.IntN(20)) * time.Millisecond)
	log.Printf("reserved %s for order %s", req.Item, req.OrderID)
	w.WriteHeader(http.StatusOK)
}

func run(addr string, h http.Handler) {
	srv := &http.Server{Addr: addr, Handler: h, ReadHeaderTimeout: 5 * time.Second}
	go func() {
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			logger.Error("listen failed", "err", err)
			os.Exit(1)
		}
	}()
	logger.Info("listening", "addr", addr)
	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGINT, syscall.SIGTERM)
	<-stop
	logger.Info("shutting down")
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	srv.Shutdown(ctx)
}
