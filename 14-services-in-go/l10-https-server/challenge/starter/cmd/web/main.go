// Command web serves notebin, a small site for sharing plain-text notes.
package main

import (
	"context"
	"database/sql"
	"flag"
	"html/template"
	"log/slog"
	"net/http"
	"os"
	"time"

	"github.com/alexedwards/scs/mysqlstore"
	"github.com/alexedwards/scs/v2"
	_ "github.com/go-sql-driver/mysql" // registers the "mysql" driver with database/sql

	"example.com/notebin/internal/models"
)

// site holds what the handlers share. Handlers are methods on it, so
// each one can reach these dependencies without globals.
type site struct {
	log      *slog.Logger
	notes    *models.NoteModel
	pages    map[string]*template.Template
	sessions *scs.SessionManager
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

	// Parse every template once, now. A broken template stops start-up
	// instead of surfacing on the first request that needs it.
	pages, err := loadTemplates("./assets/templates")
	if err != nil {
		logger.Error("cannot load templates", "err", err)
		os.Exit(1)
	}

	// Sessions live in MySQL, so they survive a restart and every replica
	// of the app sees the same ones. The browser only holds a random token.
	sessions := scs.New()
	sessions.Store = mysqlstore.New(db)
	sessions.Lifetime = 12 * time.Hour

	app := &site{
		log:      logger,
		notes:    &models.NoteModel{DB: db},
		pages:    pages,
		sessions: sessions,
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
