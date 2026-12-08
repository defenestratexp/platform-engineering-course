package models

import (
	"database/sql"
	"os"
	"strings"
	"testing"
)

// testDB opens the separate test database named by NOTEBIN_TEST_DSN and gives
// the test freshly built tables, dropped again when it ends. The DSN must
// allow multiStatements, because the schema file holds several statements.
func testDB(t *testing.T) *sql.DB {
	t.Helper()
	if testing.Short() {
		t.Skip("integration test: skipped with -short")
	}
	dsn := os.Getenv("NOTEBIN_TEST_DSN")
	if dsn == "" {
		t.Skip("integration test: NOTEBIN_TEST_DSN is not set")
	}

	db, err := sql.Open("mysql", dsn)
	if err != nil {
		t.Fatal(err)
	}
	dropAll := func() {
		if _, err := db.Exec("DROP TABLE IF EXISTS notes, users"); err != nil {
			t.Fatal(err)
		}
	}
	schema, err := os.ReadFile("testdata/schema.sql")
	if err != nil {
		t.Fatal(err)
	}
	dropAll() // an earlier run may have died half way
	if _, err := db.Exec(strings.TrimSpace(string(schema))); err != nil {
		t.Fatalf("testdata/schema.sql: %v", err)
	}
	t.Cleanup(func() {
		dropAll()
		db.Close()
	})
	return db
}
