// Command inventory serves POST /reserve {"sku": "...", "qty": N} from an in-memory stock
// table. It answers 409 when there isn't enough stock.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"sync"
	"syscall"
	"time"

	"example.com/shop/internal/telemetry"
)

type store struct {
	mu    sync.Mutex
	stock map[string]int
}

func main() {
	addr := flag.String("addr", "127.0.0.1:8081", "listen address")
	flag.Parse()
	log := slog.New(slog.NewJSONHandler(os.Stderr, nil))

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	shutdown, err := telemetry.Setup(ctx, "inventory")
	if err != nil {
		log.Error("telemetry setup", "error", err.Error())
		os.Exit(1)
	}

	s := &store{stock: map[string]int{"ABC-123": 100, "XYZ-999": 5}}
	mux := http.NewServeMux()
	mux.HandleFunc("POST /reserve", s.reserve)
	srv := &http.Server{Addr: *addr, Handler: mux, ReadHeaderTimeout: 5 * time.Second}

	go func() {
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Error("listen", "error", err.Error())
			os.Exit(1)
		}
	}()
	log.Info("inventory listening", "addr", *addr)
	<-ctx.Done()

	sctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := srv.Shutdown(sctx); err != nil {
		log.Error("shutdown", "error", err.Error())
	}
	if err := shutdown(sctx); err != nil {
		log.Error("telemetry shutdown", "error", err.Error())
	}
}

func (s *store) reserve(w http.ResponseWriter, r *http.Request) {
	var req struct {
		SKU string `json:"sku"`
		Qty int    `json:"qty"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<16)).Decode(&req); err != nil || req.SKU == "" || req.Qty < 1 {
		http.Error(w, "bad request", http.StatusBadRequest)
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	have, ok := s.stock[req.SKU]
	if !ok {
		http.Error(w, "unknown sku", http.StatusNotFound)
		return
	}
	if req.Qty > have {
		http.Error(w, "insufficient stock", http.StatusConflict)
		return
	}
	s.stock[req.SKU] = have - req.Qty
	w.WriteHeader(http.StatusOK)
}
