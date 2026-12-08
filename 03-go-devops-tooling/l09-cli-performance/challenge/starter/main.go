// Command logagg summarises access logs: requests, 5xx errors, bytes and latency
// percentiles per path.
//
// It is correct, and its output is the reference. It is also slow.
package main

import (
	"errors"
	"flag"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"sort"
	"strconv"
	"strings"
)

// timestamp host request-id method target status bytes duration
var lineRE = regexp.MustCompile(`^(\S+) (\S+) (\S+) (\S+) (/[^ ?]*)(\?\S*)? ([1-5]\d\d) (\d{1,12}) (\d{1,9})ms$`)

type pathStats struct {
	requests  int
	errors    int
	bytes     int64
	durations []int
}

type aggregate struct {
	files     int
	lines     int
	malformed int
	paths     map[string]*pathStats
	total     pathStats
}

func main() {
	os.Exit(run(os.Args[1:], os.Stdout, os.Stderr))
}

func run(args []string, stdout, stderr io.Writer) int {
	fl := flag.NewFlagSet("logagg", flag.ContinueOnError)
	fl.SetOutput(stderr)
	workers := fl.Int("workers", runtime.GOMAXPROCS(0), "files to process in parallel")
	fl.Usage = func() {
		fmt.Fprintln(stderr, "usage: logagg [-workers N] PATH...")
		fl.PrintDefaults()
	}
	if err := fl.Parse(args); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			return 0
		}
		return 2
	}
	if fl.NArg() == 0 || *workers < 1 {
		fl.Usage()
		return 2
	}

	files, err := collect(fl.Args())
	if err != nil {
		fmt.Fprintln(stderr, "logagg:", err)
		return 1
	}
	agg := &aggregate{paths: map[string]*pathStats{}}
	for _, f := range files {
		if err := agg.addFile(f); err != nil {
			fmt.Fprintln(stderr, "logagg:", err)
			return 1
		}
	}
	agg.write(stdout)
	return 0
}

// collect expands the arguments into the list of files to read. A directory is walked
// recursively for regular files whose name ends in ".log"; any other argument is read as
// a file whatever its name.
func collect(args []string) ([]string, error) {
	var files []string
	for _, a := range args {
		fi, err := os.Stat(a)
		if err != nil {
			return nil, err
		}
		if !fi.IsDir() {
			files = append(files, a)
			continue
		}
		err = filepath.WalkDir(a, func(p string, d fs.DirEntry, err error) error {
			if err != nil {
				return err
			}
			if d.Type().IsRegular() && strings.HasSuffix(d.Name(), ".log") {
				files = append(files, p)
			}
			return nil
		})
		if err != nil {
			return nil, err
		}
	}
	return files, nil
}

func (a *aggregate) addFile(name string) error {
	data, err := os.ReadFile(name)
	if err != nil {
		return err
	}
	a.files++
	for _, line := range strings.Split(string(data), "\n") {
		if line == "" {
			continue
		}
		a.lines++
		m := lineRE.FindStringSubmatch(line)
		if m == nil {
			a.malformed++
			continue
		}
		status, _ := strconv.Atoi(m[7])
		size, _ := strconv.ParseInt(m[8], 10, 64)
		dur, _ := strconv.Atoi(m[9])

		ps := a.paths[m[5]]
		if ps == nil {
			ps = &pathStats{}
			a.paths[m[5]] = ps
		}
		for _, s := range []*pathStats{ps, &a.total} {
			s.requests++
			if status >= 500 {
				s.errors++
			}
			s.bytes += size
			s.durations = append(s.durations, dur)
		}
	}
	return nil
}

// percentile is the nearest-rank percentile of sorted values: the value at rank
// ceil(p/100 * n), counting from 1. It is 0 when there are no values.
func percentile(sorted []int, p int) int {
	if len(sorted) == 0 {
		return 0
	}
	rank := (p*len(sorted) + 99) / 100
	return sorted[rank-1]
}

func (s *pathStats) line(name string) string {
	d := append([]int(nil), s.durations...)
	sort.Ints(d)
	max := 0
	if len(d) > 0 {
		max = d[len(d)-1]
	}
	return fmt.Sprintf("%s %d %d %d %d %d %d %d", name, s.requests, s.errors, s.bytes,
		percentile(d, 50), percentile(d, 95), percentile(d, 99), max)
}

func (a *aggregate) write(w io.Writer) {
	names := make([]string, 0, len(a.paths))
	for n := range a.paths {
		names = append(names, n)
	}
	sort.Strings(names)
	fmt.Fprintln(w, "PATH REQUESTS ERRORS BYTES P50 P95 P99 MAX")
	for _, n := range names {
		fmt.Fprintln(w, a.paths[n].line(n))
	}
	fmt.Fprintln(w, a.total.line("TOTAL"))
	fmt.Fprintf(w, "FILES %d LINES %d MALFORMED %d\n", a.files, a.lines, a.malformed)
}
