# f03 challenge: a regression and a lost branch

**Type:** break/fix. **Time:** 30-60 minutes.

## Setup

```bash
./setup.sh
cd work/humanize      # your clone; its remote "origin" is work/origin.git
```

`humanize` is a small Bash tool that prints byte counts in human units
(`bin/humanize 1536` prints `1.5K`). Three teammates and you work on it. `work/origin.git` is
the shared remote. Everything on its `main` has been pulled by other people.

## The tickets

> **HUM-41: `humanize 1048576` prints `1024.0K`**
>
> One mebibyte should print `1.0M`. Exact powers of 1024 are all off by one unit
> (`humanize 1024` gives `1024B`). It was right in the `v1.0` tag. Nobody knows which change
> broke it; there have been a lot of small commits since. The smoke tests in `tests/` still
> pass, so they don't cover this.
>
> Please find the commit that introduced it and write its full hash into
> `work/first-bad.txt` (that's `../first-bad.txt` from inside your clone). Then fix `main`.
> Other people have already pulled `main`, so **don't rewrite published history**.
<!-- next ticket -->
> **HUM-44: where did `--si` go?**
>
> Yesterday you finished `--si` (decimal units: `humanize --si 1500` prints `1.5kB`) on a
> local branch, `feature/si`, two commits, never pushed. While tidying branches you ran
> `git branch -D` on it by mistake. Get both commits' work onto `main` and push it. `main`
> has moved on since you branched, so expect to resolve conflicts, and keep everyone else's
> changes (for example, `-h` must still work).

## Done when

On **origin's** `main`:

- exact powers of 1024 print correctly (`1024` → `1.0K`, `1048576` → `1.0M`), and nothing
  that already worked has broken;
- `--si` works (`--si 999` → `999B`, `--si 1500` → `1.5kB`, `--si 1000000` → `1.0MB`) and
  both `-h` and `--help` mention `--si`;
- `tests/basic.sh` passes;
- the history that was already published is still there.

And in your clone: no rebase, merge, cherry-pick, revert or bisect left in progress, a clean
working tree, and local `main` equal to origin's `main`.

```bash
cd ../..          # back to challenge/
./verify.sh       # exit 0 = PASS
./teardown.sh     # deletes work/
```

## Rules

- No AI assistance. `git help <command>`, `git log`, `git reflog` and the tutorial are your
  references.
- Narrate in `MY-NOTES.md`: how many steps bisect took and why, and what you ran to find the
  lost commits.
- Don't edit `verify.sh`. Don't edit history on `work/origin.git` directly.
