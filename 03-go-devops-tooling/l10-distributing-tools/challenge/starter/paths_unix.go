// Unix-like systems (Linux and macOS) follow the XDG base directory convention.

//go:build linux

package main

import "path/filepath"

func defaultDataDir(getenv func(string) string) string {
	if d := getenv("XDG_DATA_HOME"); d != "" {
		return filepath.Join(d, "opsinfo")
	}
	return filepath.Join(getenv("HOME"), ".local", "share", "opsinfo")
}
