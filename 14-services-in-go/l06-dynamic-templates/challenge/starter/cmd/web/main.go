// Command web serves notebin, a small site for sharing plain-text notes.
package main

import (
	"context"
	"database/sql"
	"flag"
	"log/slog"
	"net/http"
	"os"
	"time"

	_ "github.com/go-sql-driver/mysql" // registers the "mysql" driver with database/sql

	"example.com/notebin/internal/models"
)

// site holds what the handlers share. Handlers are methods on it, so
// each one can reach these dependencies without globals.
type site struct {
	log   *slog.Logger
	notes *models.NoteModel
}

func main() {
	addr := flag.String("addr", ":4000", "HTTP listen address")
	dsn := flag.String("dsn", "", "MySQL data source name, e.g. user:pass@tcp(host:3306)/notebin?parseTime=true")
	flag.Parse()

	logger := slog.New(slog.NewTextHandler(os.Stdout, nil))

	db, err := connectDB(*dsn)
	if err != nil {
		logger.Error("cannot use the database", "err", err)
		os.Exit(1)
	}
	defer db.Close()

	app := &site{
		log:   logger,
		notes: &models.NoteModel{DB: db},
	}

	logger.Info("starting server", "addr", *addr)
	err = http.ListenAndServe(*addr, app.handler())
	logger.Error("server stopped", "err", err)
	os.Exit(1)
}

// connectDB builds the pool and proves it works. sql.Open only checks the DSN's
// syntax; the ping is the first time anything talks to MySQL.
func connectDB(dsn string) (*sql.DB, error) {
	db, err := sql.Open("mysql", dsn)
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(10)
	db.SetMaxIdleConns(5)
	db.SetConnMaxLifetime(5 * time.Minute)

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := db.PingContext(ctx); err != nil {
		db.Close()
		return nil, err
	}
	return db, nil
}
