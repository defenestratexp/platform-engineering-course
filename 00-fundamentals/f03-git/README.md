# f03 Git for daily work

By the end you can explain what a commit, a branch and `HEAD` really are, choose between
merge and rebase on purpose, resolve a conflict without fear, recover "lost" work from the
reflog, find a regression with `git bisect`, and undo a change safely on a shared branch.

## Why it matters on a platform team

On a platform team Git is not only for application code: Terraform, Helm values and Argo CD
manifests all live in repositories, and with GitOps a merge to `main` *is* a production
change. You will be bisecting which commit broke a pipeline, reverting a bad config change
at speed, and rebasing long-lived branches onto a moving `main`. Doing that confidently starts
with knowing the data model, because every Git command is a small operation on it.

## Concepts

### Commits are snapshots, named by their content

Git stores four kinds of **objects** in `.git/objects`, each named by a hash of its content:

- a **blob**: the bytes of one file (no name, no permissions);
- a **tree**: a directory listing: names, modes, and the hashes of blobs and sub-trees;
- a **commit**: one root tree hash, zero or more **parent** commit hashes, author,
  committer, dates and message;
- an annotated **tag**: a named, signed-or-not pointer to another object.

So a commit is a **full snapshot** of the project (through its tree), not a diff. Git computes
diffs on demand by comparing two trees. Because each commit includes its parents' hashes, a
commit's hash fixes its entire history: change anything in an old commit (a message, a date, a
file) and it gets a new hash, and so does every commit after it. That is what "rewriting
history" means, and why it is a problem for anyone who already has the old commits.

```bash
git cat-file -p HEAD            # the commit object: tree, parent(s), author, message
git cat-file -p 'HEAD^{tree}'   # the tree it points at
git rev-parse HEAD~3            # any revision expression -> a full hash
```

### Branches, tags and `HEAD` are just names

A **branch** is a file containing one commit hash (`.git/refs/heads/main`, or a line in
`.git/packed-refs`). Committing on a branch writes a new commit whose parent is the current
one and moves the branch to it. That's all a branch is: a movable pointer. A **lightweight
tag** is a pointer that isn't meant to move.

**`HEAD`** says where you are. Normally it is a **symbolic ref** to a branch
(`ref: refs/heads/main`), so a new commit moves that branch. If you check out a commit
directly, `HEAD` holds the hash itself: **detached HEAD**. Commits made there belong to no
branch, and once you switch away nothing points at them (except the reflog, below).

Remote-tracking branches such as `origin/main` are your clone's memory of where the remote's
branch was at the last `fetch`. They only move when you fetch, pull or push.

Between the commit history and your files sits the **index** (staging area): the tree that
the next commit will record. `git add` copies a file's current content into the index;
`git commit` turns the index into a tree and a commit.

| Command | Moves the branch? | Changes the index? | Changes your files? |
|---|---|---|---|
| `git switch <branch>` | moves `HEAD` to another branch | yes | yes |
| `git reset --soft <c>` | yes, to `<c>` | no | no |
| `git reset --mixed <c>` (default) | yes | yes, to `<c>` | no |
| `git reset --hard <c>` | yes | yes | yes, to `<c>` (uncommitted work is gone) |
| `git restore <file>` | no | no (unless `--staged`) | yes, that file |

### Merge and rebase

Two branches have diverged from a common ancestor, the **merge base**
(`git merge-base main feature`). There are two ways to combine them.

**Merge** (`git switch main && git merge feature`):

- If `main` hasn't moved since `feature` branched, Git simply moves `main` forward to
  `feature`'s tip: a **fast-forward**. No new commit.
- Otherwise it does a **three-way merge**: it compares the merge base with each tip, applies
  both sets of changes, and records a **merge commit** with two parents. Existing commits are
  untouched.

**Rebase** (`git switch feature && git rebase main`): Git takes each commit on `feature`
that isn't on `main`, and **replays** it, one at a time, on top of `main`'s tip. Each replayed
commit is a new commit with a new hash (its parent changed). The result is a straight line,
as if you had started the work today. The old commits still exist but nothing points at them.

| | Merge | Rebase |
|---|---|---|
| History | true shape, with merge commits | linear, easier to read and bisect |
| Existing commits | unchanged | replaced by copies |
| Conflicts | resolved once, in the merge commit | resolved per replayed commit |
| Safe on published commits | yes | **no** |

The rule: **rebase only commits nobody else has**. Rebasing your local feature branch onto
the latest `main` before opening a pull request is normal. Rebasing `main`, or any branch
others have pulled, forces everyone else to untangle the duplicate commits, and pushing it
needs `--force` (if you must, use `--force-with-lease`, which refuses when the remote moved
since you last fetched).

`git cherry-pick <commit>` is a one-commit rebase: it applies that commit's change on top of
where you are, as a new commit.

### Resolving conflicts

A conflict happens when both sides changed the same lines (or one deleted a file the other
changed) relative to the merge base. Git stops, applies everything it could, and marks the
rest:

```
<<<<<<< HEAD
timeout = 30
=======
timeout = 45
>>>>>>> feature
```

How to work through one:

1. `git status` lists the unmerged paths and tells you which operation is in progress.
2. Understand **both** intents, not just both texts: `git log --merge -p <file>` shows the
   commits on each side that touched it. Turning on the three-way style shows the base too,
   which usually makes the intent obvious:
   `git config --global merge.conflictStyle zdiff3`.
3. Edit the file to the correct combined result. Remove every marker. Run the tests.
4. `git add <file>` marks it resolved. Then `git merge --continue`, `git rebase --continue`
   or `git cherry-pick --continue`.
5. Lost? `--abort` returns you to where you started.

**"Ours" and "theirs" swap in a rebase.** In a merge, `ours` (`HEAD`) is the branch you are on
and `theirs` is the one coming in. In a rebase, Git is replaying *your* commits onto the other
branch, so `HEAD` is the other branch's tip plus whatever was already replayed: `ours` is
upstream and `theirs` is your commit. Read the labels in the markers rather than trusting the
words.

### The reflog: recovering "lost" commits

Commits are almost never lost; they become **unreachable**: no branch or tag leads to them.
Each clone keeps a **reflog**, a local journal of every value `HEAD` and each branch has had:
every commit, checkout, reset, rebase, merge and pull.

```bash
git reflog                       # HEAD's journal: HEAD@{0} now, HEAD@{1} before that, ...
git reflog show feature          # one branch's journal (gone when the branch is deleted)
git log -g --oneline             # same as git reflog, but with log formatting options
```

To recover, find the entry that pointed at the work and give it a name again:

```bash
git branch rescue HEAD@{4}       # or a hash from the reflog
git switch rescue
```

Things to know:

- The reflog is **local**. It isn't pushed or cloned, so a teammate can't recover your lost
  work from their clone.
- Deleting a branch deletes *that branch's* reflog, but `HEAD`'s reflog still records the
  commits you made while it was checked out, and the checkout that left it.
- Entries expire (by default after 90 days, or 30 for unreachable commits), and then
  `git gc` can delete the objects. Recover promptly.
- After a reset, merge or rebase, Git also sets `ORIG_HEAD` to where you were before.
  `git reset --hard ORIG_HEAD` undoes a bad rebase if you notice straight away.
- Work that never had a reflog entry (a dropped stash, for instance) can still be found with
  `git fsck --lost-found`, which lists dangling commits.

### `git bisect`: binary search through history

When something worked at commit A and is broken at commit B, the commit that broke it is
somewhere in between. `bisect` checks out the midpoint and asks you; each answer halves the
range, so N commits need about log2(N) tests: 1,000 commits take about 10 steps.

```bash
git bisect start
git bisect bad                   # the current commit is broken
git bisect good v1.0             # this one worked
# Git checks out a midpoint. Test it, then:
git bisect good                  # or: git bisect bad, or git bisect skip (can't test this one)
# ...repeat until Git prints "<hash> is the first bad commit"
git bisect reset                 # back to where you started. Don't forget this.
```

Automate it with `git bisect run <command>`. The command's exit code is the answer: **0**
means good, **1 to 127** (except 125) mean bad, **125** means skip (can't build or test this
commit), and anything above 127 stops the bisect. That makes the test script the important
part: it must test exactly the symptom, and it must run against each checked-out commit, so
keep it **outside** the repository (or untracked) so that checkouts don't change it.

```bash
cat > /tmp/is-good.sh <<'EOF'
#!/usr/bin/env bash
[ "$(./bin/tool --version 2>/dev/null)" = "2.0" ]
EOF
chmod +x /tmp/is-good.sh
git bisect start HEAD v1.0       # bad first, then good
git bisect run /tmp/is-good.sh
git bisect reset
```

Two cautions. Bisect assumes the property flips once, from good to bad. If it flaps, results
are meaningless. And if the history has merges, bisect may land on commits inside a merged
branch; that's expected, it is still searching the graph.

### Revert vs reset: undoing a change

| | `git revert <c>` | `git reset --hard <c>` |
|---|---|---|
| What it does | makes a **new commit** that applies the inverse of `<c>`'s change | moves the branch pointer **back** to `<c>`, discarding later commits from the branch |
| History | grows; the bad commit and its undo are both recorded | rewritten; later commits vanish from the branch |
| Use on shared branches | yes, this is the safe undo | no: pushing it needs a force-push and breaks other clones |
| Use on local, unpushed work | fine | fine, and often simpler |

Reverting a merge commit needs `-m 1` to say which parent is the "mainline" to keep. Note that
a reverted merge's commits are still considered merged; merging the same branch again later
won't bring them back unless you revert the revert.

A forward fix (a new commit that corrects the bug without undoing the whole change) is the
other safe option, and often the better one when the bad commit also did useful work.

## Try it

Make a scratch repository and break it on purpose. Every command below is safe to run there.

```bash
mkdir -p /tmp/gitlab && cd /tmp/gitlab && git init -q -b main
for i in 1 2 3 4 5 6 7 8; do echo "line $i" >> f.txt; git add f.txt; git commit -qm "step $i"; done
git log --oneline
```

1. **Objects.** `git cat-file -p HEAD`, then the tree, then the blob for `f.txt`. Find the
   parent chain with `git cat-file -p HEAD~1`.
2. **Reset and recover.** `git reset --hard HEAD~3`. `git log --oneline` shows five commits.
   `git reflog`, find "step 8", `git reset --hard <that hash>`. All eight are back.
3. **Delete a branch and recover it.** `git switch -c idea`, commit twice, `git switch main`,
   `git branch -D idea`. Find the commits in `git reflog` and recreate the branch.
4. **Conflict.** `git switch -c a`, change "line 2" to "line two", commit. `git switch main`,
   change "line 2" to "LINE 2", commit. `git merge a`, resolve, `git add f.txt`,
   `git merge --continue`. Now repeat on new branches with `rebase` instead and watch what
   "ours" means.
5. **Bisect.** Make a few more commits, one of which adds a line `BUG`. Then
   `git bisect start HEAD <first commit>` and
   `git bisect run sh -c '! grep -q BUG f.txt'`. Count the steps. `git bisect reset`.
6. **Revert.** `git revert --no-edit HEAD~2`. Look at `git log --oneline` and `git show HEAD`.
   Compare with what `git reset --hard HEAD~3` would have done.

`rm -rf /tmp/gitlab` when done.

## Common mistakes

- **`git push --force` after rebasing a shared branch.** Teammates' next pull shows duplicate
  commits or conflicts in code they didn't touch. Use `revert` on shared branches.
- **Panicking after `reset --hard` or `branch -D`.** The commits are in the reflog. Stop,
  run `git reflog`, and make a branch at the right entry before doing anything else.
- **Leaving a bisect running.** You are on a detached `HEAD` in the middle of history; new
  commits made there land on no branch. `git status` tells you; `git bisect reset` ends it.
- **A bisect test script inside the repo.** Checkouts change or delete it mid-bisect.
- **Resolving a conflict by picking one side wholesale** (`--ours`/`--theirs`) when both
  sides made real changes. You silently drop a teammate's work.
- **Committing with conflict markers.** `git diff --check` and a test run catch them; so does
  `grep -rn '^<<<<<<<'`.
- **Trusting "ours" during a rebase** to mean your work. It means upstream.

## Check yourself

1. Why does changing the message of a commit from last week change the hash of every commit
   after it?
2. What exactly does `git branch -D feature` delete? How do you get the work back?
3. You need to undo a commit that is already on the shared `main`. Which command, and why not
   the other one?
4. Your branch has 6 commits not on `main`. You rebase onto `main`. How many new commit
   objects are created, and what happens to the old ones?
5. `git bisect run ./test.sh` reports a "first bad commit" that obviously isn't the culprit.
   Name two likely causes.
6. During `git rebase main`, a conflict shows `<<<<<<< HEAD`. Whose change is in the `HEAD`
   section?

<details>
<summary>Answers</summary>

1. A commit's hash covers its content, including its parent's hash. A new hash for the old
   commit changes the parent hash recorded in its child, which changes the child's hash, and
   so on to the tip.
2. Only the name: the ref and that branch's reflog. The commits remain as objects. Find them
   in `HEAD`'s reflog (`git reflog`) and recreate the branch with `git branch <name> <hash>`.
3. `git revert <commit>`: it adds a new commit, so everyone else's history stays valid.
   `reset` would move `main` backwards and need a force-push, rewriting published history.
4. Six new commits (one per replayed commit, unless one becomes empty and is dropped). The
   old ones become unreachable; they stay in the reflog until it expires and `gc` removes them.
5. Any of: the test doesn't test the actual symptom (or exits non-zero for an unrelated
   reason, such as a build failure that should have been exit 125); the test script lives in
   the repo and changed during checkouts; the bug flaps rather than flipping once; a wrong
   initial good/bad mark.
6. The upstream side (`main` plus any of your commits already replayed). Your commit being
   replayed is the other side.

</details>

## More practice: the git drills

After the challenge, the [git drills](../drills/README.md#git-as-an-investigation-tool-with-f03)
use the same tools under time pressure, each on a scripted repo with hashed answers:
[r3 log forensics](../drills/r3-log-forensics/), [r4 pickaxe](../drills/r4-pickaxe-config/),
[r8 blame and ranges](../drills/r8-blame-and-ranges/), [r1 bisect run](../drills/r1-bisect-run/),
[r2 reflog recovery](../drills/r2-reflog-recover/), [r5 reverting a merge](../drills/r5-revert-merge/),
[r6 rebase conflicts](../drills/r6-rebase-conflict/) and
[r7 a log-stats script](../drills/r7-log-stats-script/).

## Further reading

- *Pro Git* (Scott Chacon and Ben Straub), 2nd ed., free at [git-scm.com/book](https://git-scm.com/book/en/v2):
  ch. 3 (Git Branching, including Rebasing), ch. 7.1 (Revision Selection), 7.7 (Reset
  Demystified), 7.8 (Advanced Merging), 7.10 (Debugging with Git: bisect), ch. 10 (Git
  Internals: objects and references).
- Git reference manual: [git-bisect](https://git-scm.com/docs/git-bisect),
  [git-reflog](https://git-scm.com/docs/git-reflog), [git-revert](https://git-scm.com/docs/git-revert),
  [git-reset](https://git-scm.com/docs/git-reset), [git-rebase](https://git-scm.com/docs/git-rebase),
  [git-merge (conflict presentation)](https://git-scm.com/docs/git-merge#_how_conflicts_are_presented).
