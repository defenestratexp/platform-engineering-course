# l01 Files and filesystems: `os`, `io/fs`, walking trees, atomic writes, `embed`

By the end you can walk a directory tree without following symlinks out of it, reason about
permission bits and the umask, replace a file so readers never see half of it, explain what
file locks do and don't guarantee, ship files inside a binary with `embed`, and test
filesystem code without touching the real disk.

## Why it matters on a platform team

A large share of ops tooling touches files: cleaning up logs on nodes, rendering config into a
mounted volume, reading the Secret or ConfigMap a pod has mounted, writing a state file a
cron job reads next time. The bugs here are quiet and expensive. A cleanup job follows a
symlink and deletes something outside its directory. A config writer crashes halfway and the
service restarts on a truncated file. A state file written with the wrong mode leaks a token
to every user on the node.

## Concepts

### Two APIs: `os` for the real disk, `io/fs` for "some tree of files"

The `os` package talks to the operating system: `os.Open`, `os.Create`, `os.OpenFile`,
`os.Remove`, `os.Rename`, `os.Stat`, `os.Lstat`, `os.ReadDir`, `os.MkdirAll`, `os.Chmod`. It
can read and write anything your process has permission for.

`io/fs` (Go 1.16) is an **interface** for a read-only tree of files. Its core is tiny:

```go
type FS interface {
	Open(name string) (fs.File, error)
}
```

Optional interfaces add capabilities (`fs.ReadDirFS`, `fs.ReadFileFS`, `fs.StatFS`,
`fs.SubFS`), and helper functions (`fs.ReadFile`, `fs.ReadDir`, `fs.WalkDir`, `fs.Glob`) use
them when they exist. Several things implement `fs.FS`:

| Value | What it is |
|---|---|
| `os.DirFS("/etc/myapp")` | a real directory, read through the OS |
| `embed.FS` | files compiled into the binary |
| `fstest.MapFS{...}` | an in-memory tree, for tests |
| `zip.Reader` | the contents of a zip archive |

Names inside an `fs.FS` are always **slash-separated and unrooted**: `"conf/app.yaml"`, never
`"/conf/app.yaml"`, `"./conf"` or `"conf\\app.yaml"`. Use the `path` package (not
`path/filepath`) to build them. `fs.ValidPath` tells you whether a name is acceptable.

Rule of thumb: code that only **reads** a tree should take an `fs.FS`. Then the same function
works on a real directory, on embedded defaults, and on a map in a unit test. Code that
writes, renames or deletes needs `os`, because `io/fs` has no write operations.

### Walking a tree: `filepath.WalkDir` and `fs.WalkDir`

```go
err := filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
	if err != nil {
		// could not read this directory (or root itself is missing)
		fmt.Fprintf(os.Stderr, "skip %s: %v\n", path, err)
		return nil // keep walking the rest of the tree
	}
	if d.IsDir() && d.Name() == ".git" {
		return filepath.SkipDir // do not descend
	}
	if !d.Type().IsRegular() {
		return nil // symlinks, sockets, devices, named pipes
	}
	fmt.Println(path)
	return nil
})
```

What actually happens, in order:

1. `WalkDir` calls `os.Lstat(root)` and calls your function for the root.
2. For each directory it reads **all** entries with one `ReadDir`, sorts them by name, and
   calls your function for each, descending into subdirectories depth-first. Output order is
   therefore deterministic (lexical), which makes tools easy to test.
3. A `fs.DirEntry` comes from the directory listing itself. `d.Name()`, `d.IsDir()` and
   `d.Type()` cost nothing extra. `d.Info()` does one more `lstat` call to get size and
   modification time, so only call it for entries you care about.
4. If reading a directory fails, your function is called a second time for that directory
   with a non-nil `err`. Returning `nil` skips it and continues; returning the error stops
   the whole walk.
5. Returning `filepath.SkipDir` from a directory skips its contents. Returning
   `filepath.SkipAll` (Go 1.20) stops the walk cleanly.

**Symlinks are not followed.** A symlink to a directory is reported as a symlink entry
(`d.Type()&fs.ModeSymlink != 0`, `d.IsDir()` false) and `WalkDir` never descends into it.
`d.Info()` describes the link itself, like `os.Lstat`. This is the right default for any tool
that deletes things. The danger comes when you call `os.Stat(path)` yourself: `Stat` follows
the link and reports the **target's** size, mode and age.

`fs.WalkDir(fsys, ".", fn)` is the same algorithm over any `fs.FS`. The older
`filepath.Walk` calls `os.Lstat` on every entry and is slower; prefer `WalkDir`.

`filepath.Rel(root, path)` turns a walked path into a path relative to the root, which is
what you usually want in output.

### Staying inside a directory: `os.Root`

Even without following symlinks during the walk, a path you build can still escape: a
user-supplied `../../etc/passwd`, or a symlink swapped in between your check and your
`os.Remove` (a TOCTOU race: time of check to time of use). Go 1.24 added `os.Root`:

```go
r, err := os.OpenRoot("/var/log/myapp")
if err != nil {
	return err
}
defer r.Close()
f, err := r.Open("api/today.log")  // fine
_, err = r.Open("../../etc/shadow") // error: path escapes from parent
err = r.Remove("api/old.log")      // removes inside the root only
```

Every operation on a `Root` resolves the name relative to the opened directory and refuses
to leave it, whether through `..` or through a symlink pointing outside. Go 1.25 added more
methods (`Chmod`, `Chtimes`, `MkdirAll`, `ReadFile`, `WriteFile`, `Rename`, `RemoveAll` and
others). `os.Root.FS()` gives you an `fs.FS` view. When a tool's whole job is "operate under
this directory and nowhere else", open a `Root`.

### Permissions, modes and the umask

`fs.FileMode` holds the permission bits (`0o644`) plus type bits (`fs.ModeDir`,
`fs.ModeSymlink`, ...). `info.Mode().Perm()` gives just the permission bits;
`info.Mode().IsRegular()` asks "plain file?".

- The mode you pass to `os.OpenFile`, `os.WriteFile` or `os.Mkdir` is **filtered by the
  process umask**. With the common umask `022`, asking for `0o666` gives `0o644`. Asking
  for `0o600` always gives `0o600` or tighter. If a file must have an exact mode, call
  `f.Chmod(mode)` after creating it.
- The mode only applies when the file is **created**. `os.WriteFile` on an existing file
  keeps that file's mode. A secrets file someone once created as `0o644` stays `0o644`.
- `os.CreateTemp` creates files as `0o600`; `os.MkdirTemp` creates directories as `0o700`.
- Directories need the `x` bit to be entered. `0o644` on a directory makes its contents
  unreachable.
- Write tokens and keys as `0o600`. The cost of getting it wrong is every other account on
  the machine (and every container sharing the volume) being able to read them.

### Atomic writes: temp file, `fsync`, rename

`os.WriteFile` opens with `O_TRUNC`: the file is emptied first, then written. A crash, a full
disk or a `kill -9` between those steps leaves an empty or half-written file, and a reader
running at the same moment can see the half. The fix relies on one property of POSIX
filesystems: **`rename(2)` within one filesystem atomically replaces the destination**.
Readers see the old file or the new file, never a mix.

```go
// WriteFileAtomic replaces path with data. Readers see the old or new contents, never a mix.
func WriteFileAtomic(path string, data []byte, perm fs.FileMode) (err error) {
	dir := filepath.Dir(path)
	tmp, err := os.CreateTemp(dir, "."+filepath.Base(path)+".tmp-*") // same directory = same filesystem
	if err != nil {
		return err
	}
	defer func() {
		if err != nil {
			os.Remove(tmp.Name()) // never leave temp files behind on failure
		}
	}()
	if _, err = tmp.Write(data); err != nil {
		tmp.Close()
		return err
	}
	if err = tmp.Chmod(perm); err != nil {
		tmp.Close()
		return err
	}
	if err = tmp.Sync(); err != nil { // data is on disk before the name points at it
		tmp.Close()
		return err
	}
	if err = tmp.Close(); err != nil { // Close can report delayed write errors (NFS, full disk)
		return err
	}
	if err = os.Rename(tmp.Name(), path); err != nil {
		return err
	}
	d, err := os.Open(dir) // make the rename itself durable
	if err != nil {
		return err
	}
	defer d.Close()
	return d.Sync()
}
```

Why each step:

- **Same directory.** A rename across filesystems fails with `invalid cross-device link`
  (`EXDEV`). `/tmp` is often a different filesystem (tmpfs) from your data.
- **`Sync` before rename.** Without it, after a power loss the rename can be on disk while
  the data isn't, leaving a zero-length file under the real name.
- **Check `Close`.** On some filesystems a write error only shows up at close.
- **`Sync` the directory.** The rename is a change to the directory. Syncing it makes the new
  name survive a crash too.
- **Clean up on failure**, or temp files pile up on every error.

A side effect worth knowing: rename creates a **new inode**. A process that already has the
old file open keeps reading the old contents until it reopens. That is exactly how Kubernetes
updates mounted ConfigMaps and Secrets: the kubelet writes a new directory and atomically
swaps a `..data` symlink, so a pod reading the file sees either version, never a mix. It is
also why a program watching a single file with inotify misses the update: the inode it
watches is never written again.

### File locks: what they do and don't do

Two copies of a cron job that both rewrite one state file will lose updates. A lock prevents
that, with caveats:

- On Linux and macOS, `syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)` takes an
  **advisory** lock: it only stops other processes that also ask for the lock. A process that
  just opens and writes the file is not stopped.
- The lock belongs to the open file and is released when the file is closed or the process
  dies. That is good: a crashed job can't leave a stale lock.
- Over **NFS** and some network filesystems, `flock` may be emulated, local-only, or not work
  at all. Don't rely on it across machines.
- Windows locks are **mandatory** and use a different API. `syscall.Flock` doesn't exist
  there, so code using it needs a build tag (`//go:build unix`).
- The common alternative, "create `job.lock` with `O_CREATE|O_EXCL` and delete it when done",
  works everywhere but leaves a **stale lock** when the process is killed. You then need a PID
  or timestamp inside the file and a rule for taking over old locks.
- Across machines (two pods, two nodes), file locks are the wrong tool. Use a lease in the
  system that coordinates them: a Kubernetes `Lease` object, a database row, or a lock in
  etcd or Consul.

Atomic rename and locking solve different problems. Rename stops readers seeing a half-written
file. A lock stops two writers from both basing their update on the same old version.

### `embed`: files inside the binary

```go
import "embed"

//go:embed defaults/*.yaml templates
var assets embed.FS

func loadDefault(name string) ([]byte, error) {
	return assets.ReadFile("defaults/" + name) // slash paths, relative to this package
}
```

- The `//go:embed` comment must sit directly above a package-level `string`, `[]byte` or
  `embed.FS` variable. For `string` and `[]byte` you still need `import _ "embed"`.
- Patterns are relative to the **package directory** and can't contain `..`. Files starting
  with `.` or `_` are skipped when a directory is embedded unless the pattern starts with
  `all:` (`//go:embed all:templates`).
- A pattern that matches nothing is a **compile error**, which is useful: a missing asset is
  caught at build time, not in production.
- `embed.FS` implements `fs.FS`, so `fs.WalkDir`, `fs.ReadFile`, `template.ParseFS` and
  `http.FileServerFS` all accept it.

A common pattern: ship defaults embedded, and let a directory on disk override them. Because
both are `fs.FS` values, a small function that tries the disk `fs.FS` first and falls back to
the embedded one covers it.

### Testing filesystem code

Two tools, for two kinds of code:

**Code that reads a tree** takes an `fs.FS`, and tests hand it a `fstest.MapFS`:

```go
func TestCountLogs(t *testing.T) {
	fsys := fstest.MapFS{
		"api/a.log":      {Data: []byte("x")},
		"api/b.log.1":    {Data: []byte("yy")},
		"api/notes.txt":  {Data: []byte("zzz")},
		"web/c.log":      {Data: []byte(""), ModTime: time.Now().Add(-48 * time.Hour)},
		"web/link.log":   {Mode: fs.ModeSymlink, Data: []byte("../api/a.log")},
	}
	got, err := countLogs(fsys)
	// ...
}
```

`MapFS` creates parent directories implicitly, and lets you set `Mode` and `ModTime`, so you
can build "a file from last week" without sleeping. `fstest.TestFS(fsys, "expected/file")`
checks that your own `fs.FS` implementation behaves correctly.

**Code that writes, renames or deletes** needs a real filesystem. Use `t.TempDir()`: each
call returns a new empty directory that is removed when the test ends, even if it fails. Set
ages with `os.Chtimes(path, atime, mtime)`, and make symlinks with `os.Symlink`. Never point
tests at a fixed path like `/tmp/test`: parallel tests and leftover state from an earlier run
will bite you.

## Try it

A walker that shows what `WalkDir` reports for symlinks, and what `os.Stat` would have told
you instead:

```bash
mkdir -p /tmp/fstry && cd /tmp/fstry && go mod init example.com/fstry
mkdir -p tree/api outside
echo "precious" > outside/keep.log
echo "old" > tree/api/old.log
ln -s ../outside tree/escape
ln -s ../../outside/keep.log tree/api/link.log
touch -d '10 days ago' tree/api/old.log outside/keep.log
cat > main.go <<'EOF'
package main

import (
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"time"
)

func main() {
	root := os.Args[1]
	filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, _ := filepath.Rel(root, p)
		li, _ := d.Info()              // lstat: the entry itself
		si, statErr := os.Stat(p)      // stat: follows symlinks
		fmt.Printf("%-14s type=%-10v lstat-age=%-4s", rel, d.Type(), age(li))
		if statErr == nil {
			fmt.Printf(" stat-age=%-4s stat-mode=%v", age(si), si.Mode())
		}
		fmt.Println()
		return nil
	})
}

func age(i fs.FileInfo) string {
	return fmt.Sprintf("%dd", int(time.Since(i.ModTime()).Hours()/24))
}
EOF
go run . tree
```

Expect five lines (`.`, `api`, `api/link.log`, `api/old.log`, `escape`). `escape` and
`api/link.log` show `type=L---------` (a symlink) and **no** entries under `escape`: the
walk didn't follow it. Compare the two ages for `api/link.log`: `lstat-age` is the link (0d),
`stat-age` is the target outside the tree (10d). A cleanup tool that used `os.Stat` would
judge that file "10 days old" and might delete it.

Then:

1. Check the umask effect: run `umask`, add `os.WriteFile("perm-test", nil, 0o666)` at the
   top of `main`, run the program again, and `ls -l perm-test`. With umask `0022` you get
   `-rw-r--r--`, not the `-rw-rw-rw-` you asked for.
2. Run `ls -i tree/api/old.log`, replace the file with `mv` from a temp file
   (`echo new > tree/api/.tmp && mv tree/api/.tmp tree/api/old.log`), and run `ls -i` again.
   The inode number changed: that is what rename-based replacement looks like.
3. Try `os.OpenRoot("tree")` and then `r.Open("escape/keep.log")`. Read the error.

`rm -rf /tmp/fstry` when done.

## Common mistakes

- **`os.Stat` inside a walk**: follows symlinks, so sizes, ages and "is this a regular file"
  describe the target, which may be outside the tree. Use `d.Type()` and `d.Info()`.
- **Treating every walk error as fatal**: one unreadable directory
  (`open /var/log/private: permission denied`) aborts the whole cleanup. Decide per error.
- **Temp file in `/tmp`, rename into place**: `rename ...: invalid cross-device link`.
- **`defer f.Close()` on a file you wrote**: the error that says the disk was full is thrown
  away.
- **Forgetting the umask** and then wondering why a file is `0o644` when you asked for `0o664`,
  or trusting `os.WriteFile`'s mode argument on a file that already exists.
- **Leading slash in an `fs.FS` name**: `open /conf/app.yaml: invalid argument`. Names in
  `fs.FS` are relative, slash-separated.
- **`filepath.Join` for `embed.FS` names**: works on Linux, breaks on Windows (`\`). Use
  `path.Join`.
- **Relying on `flock` on NFS**, or using a lock file without a stale-lock rule.

## Check yourself

1. Your walk callback does `info, _ := os.Stat(path)` and deletes files older than seven days.
   What can go wrong when the tree contains `old.log -> /data/important.db`?
2. Why must the temp file live in the same directory as the target in an atomic write?
3. A program has had `/etc/app/config.yaml` open since start-up. Your tool atomically replaces
   that file. What does the program see on its next read, and why?
4. You write a token with `os.WriteFile(p, tok, 0o600)` and `ls -l` shows `-rw-r--r--`. How?
5. Why is `fs.FS` a good parameter type for a function that validates a directory of
   manifests, and what can't that function do through it?
6. Two pods on different nodes run the same nightly job against a shared NFS volume. Is a
   `flock` on a lock file enough to stop them overlapping?

<details>
<summary>Answers</summary>

1. `os.Stat` follows the link, so the age and size are those of `/data/important.db`. If
   that file is old, the tool judges the link "old". Depending on how it deletes, it removes
   the link (surprising) or, if it resolved the path first, the target (a disaster). Use the
   `DirEntry` (lstat) and skip non-regular files.
2. `rename` is only atomic within one filesystem; across filesystems it fails with `EXDEV`.
   A temp file in the target's own directory is guaranteed to be on the same filesystem.
3. It keeps reading the **old** contents. Rename points the name at a new inode; the open
   file descriptor still refers to the old inode, which lives until the last descriptor
   closes. The program must reopen the path (or watch the directory) to see the change.
4. The file already existed with mode `0o644`. `os.WriteFile` only applies the mode when it
   creates the file. Chmod it explicitly, or write atomically through a new temp file whose
   mode you set.
5. It then works unchanged on a real directory (`os.DirFS`), embedded fixtures and an
   in-memory `fstest.MapFS` in tests. It can't modify anything: `io/fs` has no write, rename
   or remove operations.
6. No. `flock` over NFS may only be enforced locally or not at all, and it was never designed
   to coordinate machines. Use a lease in a shared system (a Kubernetes `Lease`, a database
   row) or make the job safe to run twice.

</details>

## Further reading

- *Go for DevOps* (John Doak, David Justice): ch. 4, "Filesystem Interactions".
- *Powerful Command-Line Applications in Go* (Ricardo Gerardi): ch. 3, "Working with Files in
  Go" (temporary files, cleanup with `defer`, golden-file tests) and ch. 4, "Navigating the
  File System" (walking a tree with filters, archiving with gzip, deleting with a log).
- Package docs: [os](https://pkg.go.dev/os) (see `Root`, `CreateTemp`, `Rename`),
  [io/fs](https://pkg.go.dev/io/fs), [path/filepath](https://pkg.go.dev/path/filepath)
  (`WalkDir`), [embed](https://pkg.go.dev/embed),
  [testing/fstest](https://pkg.go.dev/testing/fstest).
- Go blog: [Traversal-resistant file APIs](https://go.dev/blog/osroot).
- Linux man pages: `rename(2)`, `fsync(2)`, `flock(2)`, `umask(2)`.
