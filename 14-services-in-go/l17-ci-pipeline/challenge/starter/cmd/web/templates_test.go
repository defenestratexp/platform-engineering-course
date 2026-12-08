package main

import (
	"testing"
	"time"
)

func TestFriendlyTime(t *testing.T) {
	tokyo := time.FixedZone("JST", 9*60*60)
	tests := []struct {
		name string
		in   time.Time
		want string
	}{
		{"UTC", time.Date(2026, 5, 4, 7, 8, 0, 0, time.UTC), "4 May 2026, 07:08 UTC"},
		{"converted to UTC", time.Date(2026, 5, 4, 7, 8, 0, 0, tokyo), "3 May 2026, 22:08 UTC"},
		{"zero time", time.Time{}, ""},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			equal(t, "friendlyTime", friendlyTime(tt.in), tt.want)
		})
	}
}

func TestTemplatesLoad(t *testing.T) {
	app := newTestApp(t)
	for _, page := range []string{"home.html", "view.html", "create.html", "signup.html", "login.html", "account.html", "password.html"} {
		t.Run(page, func(t *testing.T) {
			if _, ok := app.pages[page]; !ok {
				t.Errorf("no cached template for %s", page)
			}
		})
	}
}
