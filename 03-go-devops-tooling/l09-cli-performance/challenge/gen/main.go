// Command loggen writes a deterministic corpus of synthetic access logs for the l09
// challenge. The same flags always produce byte-identical files.
//
//	go run . -out DIR [-seed N] [-files N] [-lines N] [-edge]
package main

import (
	"bufio"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"sync"
)

// rng is splitmix64: tiny, fast and identical on every platform and Go version.
type rng struct{ s uint64 }

func (r *rng) next() uint64 {
	r.s += 0x9e3779b97f4a7c15
	z := r.s
	z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9
	z = (z ^ (z >> 27)) * 0x94d049bb133111eb
	return z ^ (z >> 31)
}

func (r *rng) intn(n int) int { return int(r.next() % uint64(n)) }

// weighted picks an index from cumulative weights.
func (r *rng) weighted(cum []int) int {
	x := r.intn(cum[len(cum)-1])
	for i, c := range cum {
		if x < c {
			return i
		}
	}
	return len(cum) - 1
}

func cumulative(w []int) []int {
	c := make([]int, len(w))
	t := 0
	for i, v := range w {
		t += v
		c[i] = t
	}
	return c
}

var (
	paths = []string{
		"/", "/healthz", "/readyz", "/metrics", "/login", "/logout",
		"/api/v1/orders", "/api/v1/orders/export", "/api/v1/items", "/api/v1/items/search",
		"/api/v1/users", "/api/v1/users/me", "/api/v1/carts", "/api/v1/carts/checkout",
		"/api/v1/payments", "/api/v1/payments/refund", "/api/v1/inventory", "/api/v1/shipping/quote",
		"/api/v2/orders", "/api/v2/items", "/api/v2/recommendations", "/api/v2/search",
		"/static/app.js", "/static/app.css", "/static/logo.svg", "/favicon.ico",
		"/admin", "/admin/audit", "/admin/flags", "/webhooks/payments", "/webhooks/shipping",
		"/graphql", "/v1/traces", "/v1/metrics", "/robots.txt", "/sitemap.xml",
	}
	pathCum   = cumulative([]int{40, 90, 90, 60, 20, 8, 120, 6, 150, 70, 40, 80, 60, 25, 30, 4, 35, 15, 50, 60, 45, 70, 90, 85, 40, 30, 6, 3, 3, 12, 8, 55, 25, 25, 5, 3})
	methods   = []string{"GET", "POST", "PUT", "DELETE", "PATCH", "HEAD"}
	methodCum = cumulative([]int{70, 15, 6, 4, 3, 2})
	statuses  = []int{200, 201, 204, 301, 304, 400, 401, 403, 404, 429, 500, 502, 503, 504}
	statusCum = cumulative([]int{780, 40, 30, 10, 40, 20, 10, 5, 35, 10, 8, 4, 6, 2})
	queries   = []string{"?page=2", "?page=3&limit=50", "?q=boots", "?sort=desc&limit=100", "?id=42", "?"}
	hexdigits = "0123456789abcdef"
)

// skewed returns a value in [0, max) biased towards small numbers.
func (r *rng) skewed(max int) int {
	v := r.intn(max)
	v = v * r.intn(max) / max
	return v * r.intn(max) / max
}

func appendLine(b []byte, r *rng, host string, day, seq int) []byte {
	ms := seq * 37 % 86400000
	b = append(b, "2026-11-"...)
	b = appendPad(b, day, 2)
	b = append(b, 'T')
	b = appendPad(b, ms/3600000, 2)
	b = append(b, ':')
	b = appendPad(b, ms/60000%60, 2)
	b = append(b, ':')
	b = appendPad(b, ms/1000%60, 2)
	b = append(b, '.')
	b = appendPad(b, ms%1000, 3)
	b = append(b, "Z "...)
	b = append(b, host...)
	b = append(b, " req="...)
	x := r.next()
	for i := 0; i < 16; i++ {
		b = append(b, hexdigits[x&15])
		x >>= 4
	}
	b = append(b, ' ')
	b = append(b, methods[r.weighted(methodCum)]...)
	b = append(b, ' ')
	b = append(b, paths[r.weighted(pathCum)]...)
	if r.intn(10) < 3 {
		b = append(b, queries[r.intn(len(queries))]...)
	}
	b = append(b, ' ')
	b = strconv.AppendInt(b, int64(statuses[r.weighted(statusCum)]), 10)
	b = append(b, ' ')
	b = strconv.AppendInt(b, int64(r.skewed(2000000)), 10)
	b = append(b, ' ')
	b = strconv.AppendInt(b, int64(1+r.skewed(30000)), 10)
	b = append(b, "ms"...)
	return b
}

func appendPad(b []byte, v, width int) []byte {
	s := strconv.Itoa(v)
	for i := len(s); i < width; i++ {
		b = append(b, '0')
	}
	return append(b, s...)
}

// malform damages a valid line in one of several documented ways.
func malform(line []byte, r *rng) []byte {
	out := make([]byte, 0, len(line)+8)
	switch r.intn(9) {
	case 0: // truncated
		return append(out, line[:1+r.intn(len(line)-1)]...)
	case 1: // a double space somewhere
		i := indexNth(line, ' ', 1+r.intn(7))
		out = append(out, line[:i]...)
		return append(append(out, ' '), line[i:]...)
	case 2: // an extra field at the end
		return append(append(out, line...), " extra"...)
	case 3: // duration without the unit
		return append(out, line[:len(line)-2]...)
	case 4: // status out of range
		i := indexNth(line, ' ', 5)
		out = append(out, line[:i+1]...)
		out = append(out, "600"...)
		return append(out, line[i+4:]...)
	case 5: // bytes not a number
		i, j := indexNth(line, ' ', 6), indexNth(line, ' ', 7)
		out = append(out, line[:i+1]...)
		out = append(out, '-')
		return append(out, line[j:]...)
	case 6: // trailing space
		return append(append(out, line...), ' ')
	case 7: // leading space
		return append(append(out, ' '), line...)
	default: // path without the leading slash
		i := indexNth(line, ' ', 4)
		out = append(out, line[:i+1]...)
		return append(out, line[i+2:]...)
	}
}

// indexNth returns the index of the nth occurrence (1-based) of c in b.
func indexNth(b []byte, c byte, n int) int {
	for i, x := range b {
		if x == c {
			n--
			if n == 0 {
				return i
			}
		}
	}
	return len(b)
}

func writeFile(path string, seed uint64, day, lines int, host string) error {
	f, err := os.Create(path)
	if err != nil {
		return err
	}
	w := bufio.NewWriterSize(f, 1<<20)
	r := &rng{s: seed}
	var line []byte
	for i := 0; i < lines; i++ {
		line = appendLine(line[:0], r, host, day, i)
		switch {
		case r.intn(1000) < 4:
			line = malform(line, r)
		case r.intn(4000) == 0:
			w.WriteByte('\n') // a blank line
		}
		w.Write(line)
		w.WriteByte('\n')
	}
	if err := w.Flush(); err != nil {
		f.Close()
		return err
	}
	return f.Close()
}

// edgeCases are lines and files that exercise every rule in the challenge README.
func writeEdge(dir string) error {
	files := map[string]string{
		"edge/no-trailing-newline.log": "2026-11-01T00:00:00Z web-01 req=1 GET /api/v1/items 200 10 5ms\n" +
			"2026-11-01T00:00:01Z web-01 req=2 GET /api/v1/items?x=1 503 0 7ms",
		"edge/empty.log": "",
		"edge/blank-lines.log": "\n\n2026-11-01T00:00:02Z web-02 req=3 POST /login 401 12 3ms\n\n\n" +
			"2026-11-01T00:00:03Z web-02 req=4 GET / 200 000 007ms\n\n",
		"edge/odd-but-valid.log": "a b c d /a? 200 1 1ms\n" +
			"a b c d /a?b?c 599 999999999999 999999999ms\n" +
			"a b c d /?q 100 0 0ms\n" +
			"x y z GETX /%20space 500 5 2ms\n",
		"edge/all-malformed.log": "garbage\n" +
			"a b c d /a 200 1 1 ms\n" +
			"a b c d /a 200 1 1000000000ms\n" +
			"a b c d /a 200 1234567890123 1ms\n" +
			"a b c d /a 099 1 1ms\n" +
			"a b c d /a 20 1 1ms\n" +
			"a b c d /a 2000 1 1ms\n" +
			"a b c d a 200 1 1ms\n" +
			"a b c /a 200 1 1ms\n" +
			"a b c d e /a 200 1 1ms\n" +
			"a b c d /a 200 1.5 1ms\n" +
			"a b c d /a 200 1 -1ms\n" +
			"a b c d /a 200 1 ms\n",
		"edge/deeper/nested/more.log":  "2026-11-01T00:00:04Z web-03 req=5 GET /api/v1/items/search?q=x 200 300 12ms\n",
		"edge/notes.txt":               "2026-11-01T00:00:05Z web-03 req=6 GET /ignored 200 1 1ms\n",
		"edge/rotated.log.1":           "2026-11-01T00:00:06Z web-03 req=7 GET /ignored 200 1 1ms\n",
		"edge/archive.log.gz":          "not gzip, and not a .log file either\n",
		"edge/deeper/plain-named-file": "2026-11-01T00:00:07Z web-04 req=8 DELETE /api/v1/carts 204 0 9ms\n",
	}
	for name, body := range files {
		p := filepath.Join(dir, name)
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			return err
		}
		if err := os.WriteFile(p, []byte(body), 0o644); err != nil {
			return err
		}
	}
	// A symlink to a .log file is not a regular file, so a directory walk skips it.
	return os.Symlink("no-trailing-newline.log", filepath.Join(dir, "edge", "link.log"))
}

func main() {
	out := flag.String("out", "", "output directory (created)")
	seed := flag.Uint64("seed", 1, "random seed")
	nfiles := flag.Int("files", 160, "number of .log files")
	lines := flag.Int("lines", 14500, "lines per file")
	edge := flag.Bool("edge", false, "also write the edge-case files under OUT/edge")
	flag.Parse()
	if *out == "" || *nfiles < 1 || *lines < 1 {
		fmt.Fprintln(os.Stderr, "usage: loggen -out DIR [-seed N] [-files N] [-lines N] [-edge]")
		os.Exit(2)
	}
	hosts := 8
	if *nfiles < hosts {
		hosts = *nfiles
	}
	for h := 1; h <= hosts; h++ {
		if err := os.MkdirAll(filepath.Join(*out, fmt.Sprintf("web-%02d", h)), 0o755); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
	}
	// Decoys that a directory walk must skip.
	os.WriteFile(filepath.Join(*out, "README.txt"), []byte("synthetic access logs\n"), 0o644)
	os.WriteFile(filepath.Join(*out, "web-01", "rotated.log.1"), []byte("garbage that must not be read\n"), 0o644)

	sem := make(chan struct{}, runtime.GOMAXPROCS(0))
	var wg sync.WaitGroup
	errs := make(chan error, *nfiles)
	for i := 0; i < *nfiles; i++ {
		host := fmt.Sprintf("web-%02d", i%hosts+1)
		day := i/hosts%28 + 1
		name := filepath.Join(*out, host, fmt.Sprintf("access-%03d.log", i))
		s := *seed*1_000_003 + uint64(i)
		wg.Add(1)
		sem <- struct{}{}
		go func() {
			defer wg.Done()
			defer func() { <-sem }()
			if err := writeFile(name, s, day, *lines, host); err != nil {
				errs <- err
			}
		}()
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	if *edge {
		if err := writeEdge(*out); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
	}
}
