// Command web serves notebin, a small site for sharing plain-text notes.
package main

import (
	"context"
	"crypto/tls"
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

	"example.com/notebin/assets"
	"example.com/notebin/internal/models"
)

// site holds what the handlers share. Handlers are methods on it, so
// each one can reach these dependencies without globals.
type site struct {
	log      *slog.Logger
	notes    noteStore
	users    userStore
	pages    map[string]*template.Template
	sessions *scs.SessionManager
	debug    bool
}

// noteStore and userStore are what the handlers need from the data layer.
// They are declared here, by the consumer, so tests can swap in fakes that
// need no database.
type noteStore interface {
	Create(title, body string, days int) (int, error)
	ByID(id int) (models.Note, error)
	Recent() ([]models.Note, error)
}

type userStore interface {
	Create(name, email, password string) error
	Authenticate(email, password string) (int, error)
	Exists(id int) (bool, error)
	ByID(id int) (models.User, error)
	ChangePassword(id int, current, next string) error
}

func main() {
	addr := flag.String("addr", ":4000", "HTTP listen address")
	dsn := flag.String("dsn", "", "MySQL data source name, e.g. user:pass@tcp(host:3306)/notebin?parseTime=true")
	tlsCert := flag.String("tls-cert", "./assets/tls/cert.pem", "TLS certificate file (PEM)")
	tlsKey := flag.String("tls-key", "./assets/tls/key.pem", "TLS private key file (PEM)")
	debug := flag.Bool("debug", false, "show error details and stack traces in responses (never in production)")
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
	pages, err := loadTemplates(assets.Files)
	if err != nil {
		logger.Error("cannot load templates", "err", err)
		os.Exit(1)
	}

	// Sessions live in MySQL, so they survive a restart and every replica
	// of the app sees the same ones. The browser only holds a random token.
	sessions := scs.New()
	sessions.Store = mysqlstore.New(db)
	sessions.Lifetime = 12 * time.Hour
	sessions.Cookie.Secure = true // only ever sent over HTTPS

	app := &site{
		log:      logger,
		notes:    &models.NoteModel{DB: db},
		users:    &models.UserModel{DB: db},
		pages:    pages,
		sessions: sessions,
		debug:    *debug,
	}

	srv := &http.Server{
		Addr:    *addr,
		Handler: app.handler(),
		// net/http logs its own problems (TLS handshake failures, panics it
		// recovers) through ErrorLog. Route them into the structured log.
		ErrorLog: slog.NewLogLogger(logger.Handler(), slog.LevelError),
		TLSConfig: &tls.Config{
			MinVersion: tls.VersionTLS13,
		},
		// The TLS handshake must finish within the shortest of these, so a
		// client that connects and says nothing is dropped after 4s.
		ReadHeaderTimeout: 4 * time.Second,
		// Headers plus body.
		ReadTimeout: 8 * time.Second,
		// From the end of the request headers to the end of the response:
		// longer than ReadTimeout, or a slow upload leaves no time to answer.
		WriteTimeout: 15 * time.Second,
		// How long an idle keep-alive connection is kept open.
		IdleTimeout:    90 * time.Second,
		MaxHeaderBytes: 64 << 10,
	}

	logger.Info("starting server", "addr", srv.Addr)
	err = srv.ListenAndServeTLS(*tlsCert, *tlsKey)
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
