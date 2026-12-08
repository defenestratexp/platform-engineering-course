// Command web serves notebin, a small site for sharing plain-text notes.
package main

import (
	"flag"
	"log/slog"
	"net/http"
	"os"
)

// site holds what the handlers share. Handlers are methods on it, so
// each one can reach these dependencies without globals.
type site struct {
	log *slog.Logger
}

func main() {
	addr := flag.String("addr", ":4000", "HTTP listen address")
	flag.Parse()

	logger := slog.New(slog.NewTextHandler(os.Stdout, nil))
	app := &site{log: logger}

	logger.Info("starting server", "addr", *addr)
	err := http.ListenAndServe(*addr, app.handler())
	// slog has no Fatal: log at ERROR, then exit by hand. Deferred calls in
	// main would not run after os.Exit, so keep main free of them.
	logger.Error("server stopped", "err", err)
	os.Exit(1)
}
