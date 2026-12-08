package main

import "path/filepath"

// defaultDataDir is under %LocalAppData% on Windows.
func defaultDataDir(getenv func(string) string) string {
	if d := getenv("LocalAppData"); d != "" {
		return filepath.Join(d, "opsinfo")
	}
	return filepath.Join(getenv("USERPROFILE"), "AppData", "Local", "opsinfo")
}
