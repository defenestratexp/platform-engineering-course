// Command frontend serves GET /checkout?sku=...&qty=... and reserves stock by calling the
// inventory service.
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"syscall"
	"time"

	"example.com/shop/internal/telemetry"
)

var errOutOfStock = errors.New("out of stock")

type handler struct {
	inventory string
	client    *http.Client
}

func main() {
	addr := flag.String("addr", "127.0.0.1:8080", "listen address")
	inventory := flag.String("inventory", "http://127.0.0.1:8081", "inventory service base URL")
	flag.Parse()
	log := slog.New(slog.NewJSONHandler(os.Stderr, nil))

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	shutdown, err := telemetry.Setup(ctx, "frontend")
	if err != nil {
		log.Error("telemetry setup", "error", err.Error())
		os.Exit(1)
	}

	h := &handler{inventory: *inventory, client: &http.Client{Timeout: 5 * time.Second}}
	mux := http.NewServeMux()
	mux.HandleFunc("GET /checkout", h.checkout)
	srv := &http.Server{Addr: *addr, Handler: mux, ReadHeaderTimeout: 5 * time.Second}

	go func() {
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Error("listen", "error", err.Error())
			os.Exit(1)
		}
	}()
	log.Info("frontend listening", "addr", *addr)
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

func (h *handler) checkout(w http.ResponseWriter, r *http.Request) {
	sku := r.URL.Query().Get("sku")
	qty, err := strconv.Atoi(r.URL.Query().Get("qty"))
	if sku == "" || err != nil || qty < 1 {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "need sku and a positive qty"})
		return
	}
	switch err := h.reserve(r.Context(), sku, qty); {
	case errors.Is(err, errOutOfStock):
		writeJSON(w, http.StatusConflict, map[string]string{"error": "out of stock"})
	case err != nil:
		writeJSON(w, http.StatusBadGateway, map[string]string{"error": err.Error()})
	default:
		writeJSON(w, http.StatusOK, map[string]any{"sku": sku, "qty": qty, "status": "reserved"})
	}
}

func (h *handler) reserve(ctx context.Context, sku string, qty int) error {
	body, err := json.Marshal(map[string]any{"sku": sku, "qty": qty})
	if err != nil {
		return err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, h.inventory+"/reserve", bytes.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := h.client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 1<<20))
	switch resp.StatusCode {
	case http.StatusOK:
		return nil
	case http.StatusConflict:
		return errOutOfStock
	default:
		return fmt.Errorf("inventory: %s", resp.Status)
	}
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}
