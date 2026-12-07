// modproxy turns the vX.Y.Z tags of a git repo into a file-system Go module proxy
// (go.dev/ref/mod#goproxy-protocol), so verify.sh can consume your releases exactly the
// way another team would: by version, through GOPROXY, never by local path.
//
//	go run ./modproxy <repo> <out-dir>
//
// Standard library only. It reads tags; it never changes your repo.
package main

import (
	"archive/zip"
	"bytes"
	"fmt"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
)

var semverTag = regexp.MustCompile(`^v(\d+)\.(\d+)\.(\d+)(-[0-9A-Za-z.-]+)?$`)
var moduleLine = regexp.MustCompile(`(?m)^module\s+(\S+)`)

func git(repo string, args ...string) ([]byte, error) {
	return exec.Command("git", append([]string{"-C", repo}, args...)...).Output()
}

func die(f string, a ...any) { fmt.Fprintf(os.Stderr, "modproxy: "+f+"\n", a...); os.Exit(2) }

func main() {
	if len(os.Args) != 3 {
		die("usage: modproxy <repo> <out-dir>")
	}
	repo, out := os.Args[1], os.Args[2]
	tags, err := git(repo, "tag", "--list", "v*")
	if err != nil {
		die("git tag: %v", err)
	}
	lists := map[string][]string{}
	for _, tag := range strings.Fields(string(tags)) {
		m := semverTag.FindStringSubmatch(tag)
		if m == nil {
			continue
		}
		suffix := ""
		if m[1] != "0" && m[1] != "1" {
			suffix = "/v" + m[1]
		}
		// The module for this tag: the root go.mod, or a major-version subdirectory.
		dir := ""
		gomod, err := git(repo, "show", tag+":go.mod")
		mod := ""
		if err == nil {
			if mm := moduleLine.FindSubmatch(gomod); mm != nil {
				mod = string(mm[1])
			}
		}
		if suffix != "" && !strings.HasSuffix(mod, suffix) {
			if sub, err := git(repo, "show", tag+":v"+m[1]+"/go.mod"); err == nil {
				dir, gomod = "v"+m[1], sub
				if mm := moduleLine.FindSubmatch(sub); mm != nil {
					mod = string(mm[1])
				}
			}
		}
		if mod == "" {
			fmt.Fprintf(os.Stderr, "modproxy: %s: no go.mod, skipped\n", tag)
			continue
		}
		if !strings.HasSuffix(mod, suffix) || (suffix == "" && regexp.MustCompile(`/v\d+$`).MatchString(mod)) {
			fmt.Fprintf(os.Stderr, "modproxy: %s: module %s doesn't match the tag's major version, skipped\n", tag, mod)
			continue
		}
		if err := writeVersion(repo, out, mod, tag, dir, gomod); err != nil {
			die("%s: %v", tag, err)
		}
		lists[mod] = append(lists[mod], tag)
		fmt.Printf("%s@%s\n", mod, tag)
	}
	for mod, vs := range lists {
		sort.Strings(vs)
		os.WriteFile(filepath.Join(out, mod, "@v", "list"), []byte(strings.Join(vs, "\n")+"\n"), 0o644)
	}
}

func writeVersion(repo, out, mod, tag, dir string, gomod []byte) error {
	vdir := filepath.Join(out, mod, "@v")
	if err := os.MkdirAll(vdir, 0o755); err != nil {
		return err
	}
	when, err := git(repo, "log", "-1", "--format=%cI", tag)
	if err != nil {
		return err
	}
	info := fmt.Sprintf(`{"Version":%q,"Time":%q}`+"\n", tag, strings.TrimSpace(string(when)))
	if err := os.WriteFile(filepath.Join(vdir, tag+".info"), []byte(info), 0o644); err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(vdir, tag+".mod"), gomod, 0o644); err != nil {
		return err
	}
	args := []string{"ls-tree", "-r", "-z", "--name-only", tag}
	if dir != "" {
		args = append(args, "--", dir)
	}
	names, err := git(repo, args...)
	if err != nil {
		return err
	}
	var files []string
	nested := map[string]bool{}
	for _, n := range strings.Split(strings.TrimRight(string(names), "\x00"), "\x00") {
		rel := strings.TrimPrefix(n, dir+"/")
		if dir == "" {
			rel = n
		}
		if path.Base(rel) == "go.mod" && rel != "go.mod" {
			nested[path.Dir(rel)] = true
		}
		files = append(files, rel)
	}
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for _, rel := range files {
		if strings.HasPrefix(rel, "vendor/") || inNested(rel, nested) {
			continue
		}
		src := rel
		if dir != "" {
			src = dir + "/" + rel
		}
		data, err := git(repo, "show", tag+":"+src)
		if err != nil {
			continue // submodule or similar
		}
		w, err := zw.Create(mod + "@" + tag + "/" + rel)
		if err != nil {
			return err
		}
		w.Write(data)
	}
	if err := zw.Close(); err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(vdir, tag+".zip"), buf.Bytes(), 0o644)
}

func inNested(rel string, nested map[string]bool) bool {
	for d := path.Dir(rel); d != "." && d != "/"; d = path.Dir(d) {
		if nested[d] {
			return true
		}
	}
	return false
}
