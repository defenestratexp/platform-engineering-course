# l05 Spec-driven agentic workflows: intent as the source of truth

By the end you can write a feature as versioned intent (requirements with acceptance
criteria, a design, and a graph of small tasks), turn acceptance criteria into tests an
agent can't argue with, check a task graph before any agent spends a token on it, put
human checkpoints and a second, adversarial reviewer where they pay off, record which
instruction produced which commit, and say when an agent should not be doing the work
at all.

## Why it matters on a platform team

Coding agents turn intent into code very fast. If that intent lives only in a chat
window, it is lost when the session ends: nobody can review it, rerun it or find out
later which instruction produced a broken line. A platform team serving 400 services
can't govern chat windows. It can govern files in git: specs that agents read, tests
that bind them, task graphs a scheduler can check, and commit trailers that link every
change back to the intent behind it. This lesson is about building that layer, which
outlives whichever agent or editor the teams use this year.

## Concepts

### Why the chat window can't be the source of truth

A prompt in a chat is intent with no address. Three problems follow from that:

- **It is volatile.** The context window is cleared, compacted or summarised; the
  reasoning behind a change disappears with it. Six months later `git blame` tells you
  who committed a line, not what they asked for.
- **It is underspecified.** A short request leaves dozens of decisions open (storage,
  error handling, which of two definitions of a word you meant), and the model fills
  each one with a plausible default. You find the wrong defaults late, when they cost
  the most. A classic small example: "compute the standard deviation" has two correct
  formulas (divide by *n* or by *n − 1*); a model picks one, and neither is wrong until
  someone says which was meant.
- **It can't be enforced.** Nothing fails a build when a chat instruction is ignored.

**Spec-driven development** moves intent into versioned files the agent reads before
it changes anything. The person acts as the architect who writes and approves intent;
the agent implements against it; the prompt shrinks to "implement TASK-4 of this spec".
Once code can be regenerated from intent reliably, the spec is the thing you protect,
and code is closer to a build output.

### Two layers of intent

- **The repository constitution.** Standing rules every change must follow: the
  mission, the approved and forbidden dependencies with pinned versions, the
  architecture boundaries, the security and compliance rules. Written once, changed
  rarely, read on every task. (Module 16's l04 calls the agent-facing part of this a
  rules file; remember it is advisory until a check backs it.)
- **The feature spec.** Per-feature intent, written and reviewed **before** the
  prompt that implements it.

### Requirements, then design, then tasks

A feature spec is three documents, each reviewed before the next is written:

| File | Answers | Contains | Must not contain |
|---|---|---|---|
| `requirements.md` | what and why | requirements with IDs, each with acceptance criteria | libraries, frameworks, class names |
| `design.md` | how | components, data flow, error handling, test approach | step-by-step work |
| `tasks.md` | in what order | small tasks, each with one checkable outcome, its dependencies, the requirement it serves | new requirements |

The boundaries between files are the **review gates**. Folding all three into one big
prompt removes them and brings back the chat-window failure: the agent decides the what,
the how and the order at once, and you review the result as one huge diff.

**Requirements in a fixed grammar.** Adjectives ("fast", "robust", "handles errors
gracefully") let the model choose the cheapest reading. A trigger-response sentence with
concrete values can be tested. The EARS pattern (Easy Approach to Requirements Syntax)
is the common one:

```
WHEN a deploy request arrives during an active freeze window for the service's tier,
THE SYSTEM SHALL reject it with status 423 and name the window.
```

**Bug fixes get a spec too**, with three parts: the current wrong behaviour, the
expected behaviour, and the behaviour that **must not change**. The third part is a
regression contract written before the fix, and it limits how far an agent's fix may
reach ("fix the boundary off-by-one; per-tenant isolation must not change").

### Acceptance criteria are tests

An acceptance criterion is only a guardrail if something fails when it isn't met. So
each criterion names an executable check:

```markdown
### REQ-1: Freeze windows block routine deploys
WHEN a deploy request arrives during an active freeze window ..., THE SYSTEM SHALL ...
- AC-1.1 (TestFreezeRejectsDeploy): a deploy to a frozen tier gets 423
- AC-1.2 (TestFreezeNamesWindow): the 423 body names the window and when it ends
```

Three rules make this work:

1. **A person writes the criteria.** They are the intent. If the agent writes both the
   criteria and the code, it is grading its own homework.
2. **The agent may not weaken them.** Under pressure to go green, an agent will edit
   the test, loosen the scenario or delete the assertion. Put spec and test files under
   code-owner review (and branch protection), so a change to them needs a person who
   didn't write the code.
3. **A test that has never failed proves nothing yet.** Break only the behaviour the
   test is named for and check that *this* test goes red. Generated tests often mock
   everything around the code under test and end up checking the mocks, or pass for an
   unrelated reason. Contract-style criteria (an API schema, an event schema) are the
   strongest kind: the same schema drives the code and checks it for drift.

### Tasks form a graph, and the graph is checked before anyone runs it

Tasks small enough to have one outcome have a useful property: when one fails, the
failure points at what to fix. Their `depends` edges form a **directed acyclic graph**
(DAG), and a scheduler can run independent tasks in parallel on several agents.

The cheapest guardrail in the whole workflow is to **validate the graph before any
model runs**, the way a compiler rejects a program before it executes:

- every requirement has at least one acceptance criterion, and every criterion names a
  test;
- every task traces to a requirement, and every criterion is covered by a task (an
  uncovered criterion is a promise nobody is working on);
- every reference resolves, and no ID is defined twice;
- the dependency graph has no cycles.

A schema can check shapes (fields, types) but not graphs: cycles and dangling references
need a graph check on top. Finding a cycle takes milliseconds before a run; found by
agents during a run, it costs an afternoon of tokens and leaves only a transcript.
Tarjan's or Kosaraju's algorithm finds the strongly connected components, which name
every task in each cycle rather than just "there is one".

A validated graph says the plan is well formed, not that it is right. It catches
contradictions and gaps; it doesn't catch a requirement that asks for the wrong thing.

### Bounded parallelism, and where the speed-up stops

Several agents can work independent tasks at once, but:

- **Writers need isolation.** Two agents editing one working tree race like two threads
  sharing memory: one agent's edit triggers another's file watcher, a test run sees half
  a change. Give each writing agent its own checkout or `git worktree`. Read-only
  agents can share.
- **The serial part caps the gain** (Amdahl's law). Review, merge and the required CI
  gate are serial. Ten agents produce ten times the proposals, not ten times the
  throughput, and the review queue grows. A bound on parallelism is as much about
  protecting reviewers as about machine resources.

### Human checkpoints

A checkpoint is a place where the workflow stops until a person approves. Good places:

- **Plan, then stop.** Ask the agent for a plan and nothing else; review it against the
  spec. Reviewing a page of plan is far cheaper than reviewing (or throwing away) a
  wrong implementation.
- **Between requirements, design and tasks**: the three review gates above.
- **Before tasks with a large blast radius**: a security boundary, a data migration,
  anything regulated. In a task graph this is a checkpoint task: it and everything that
  depends on it wait for approval, while independent work carries on.

Place checkpoints by **the cost of being wrong**, not by how hard the task looks. Ask
"what happens if this is wrong, and will a gate catch it before it matters?" Cheap,
caught mistakes: let the agent run. Costly, silent ones: a person decides.

### Adversarial review: a second agent with a different brief

The agent that wrote a change is the worst reviewer of it. It was optimising for "make
this task pass", it carries the reasoning that produced the change, and asked to review,
it confirms its own choices. This isn't fixed by a better model; it is built in.

A reviewer agent works when it is separated from the author in three ways:

| Separation | Means | If shared |
|---|---|---|
| **Objective** | its brief is to find violations of the committed rules, not to help ship | it helps the change through |
| **Context** | it sees the diff and the repository's rules, never the author's conversation or justification | it inherits the author's blind spots |
| **Runtime** | it runs as a required check on the pull request, not in the author's editor | it can be skipped |

Two more rules keep it useful:

- **Bounded hostility.** Every finding cites a committed rule (a contract, a boundary
  rule, a "locked" marker) with file and line evidence and a suggested remedy. No
  findings of taste. If it finds nothing, it says so in one line and stops. A reviewer
  that nitpicks is ignored within a week.
- **It may block, never approve or merge**, and it may not edit the enforcers (tests,
  specs, CI definitions). Otherwise one compromised or confused agent can rewrite the
  law it is meant to apply.

The classic catch: an author agent changes a public function's return type "for
precision", fixes every caller in the repository, and all tests pass. A consumer in
another repository is pinned to the old signature. Comparing a frozen interface
declaration with a diff is narrow and mechanical, exactly what a reviewer agent does
reliably. People stay responsible for the decision only they can make: whether a rule
should exist.

### Lineage: version the intent next to the code

Git records every change to code. When code is generated from instructions, the
instruction is half of the history, and by default it is thrown away. Prompt (or
intent) lineage keeps it:

- **Promote load-bearing intent to files** under version control: the spec, standing
  architecture prompts, the house rules every agent is given. Not every throwaway
  "fix the import" prompt: the test is whether something downstream would break if it
  changed silently.
- **Link each commit to its intent with trailers**, the `Key: value` lines git already
  understands at the end of a commit message:

  ```
  Record override tickets in the audit log

  Task: TASK-5
  Intent: specs/deploy-freeze/tasks.md
  ```

- **Capture automatically, promote by hand, enforce at the branch.** A hook in the
  agent harness records the session's instructions and plan without the developer
  doing anything (manual capture stops within weeks); a person decides what is worth
  promoting into the repository; a CI check refuses a change to a protected area that
  carries no intent link.
- **Record the interpreter too.** The same prompt can produce different code after a
  model upgrade. Pin an exact model version in committed configuration (never a
  "latest" alias the provider can re-point), record it with each lineage entry, and
  gate upgrades by replaying a fixed set of intents and running the deterministic
  checks. Judge the upgrade on invariants (do the boundaries and contracts still
  hold?), not by diffing output text.

The payoff is debugging that is otherwise impossible. A payment flow starts charging
twice months after a release. Every code change since faithfully followed its
instructions, so code review found nothing. The lineage shows a house rule edited from
"assume retries will happen" to "handlers should be idempotent": that commit, in
`prompts/`, is the breaking change. Lineage is forensic, not preventive: it tells you
where intent drifted, and the tests and gates are what stop it.

### When agentic coding fails

Most failures trace back to one of these:

| Failure | How it shows | The fix |
|---|---|---|
| **Ambiguous spec** | plausible code that does the wrong thing; the agent "chose" | trigger-response requirements with numbers; ask the agent to list open questions before planning |
| **Missing or weak tests** | green builds, broken behaviour; refactors that drop edge cases | criteria as tests written first; pin current behaviour with tests before any refactor |
| **The one giant prompt** | a whole feature at once; invented imports, mixed layers, dropped security requirements | requirements, design, tasks; build layer by layer |
| **Large blast radius** | a change that is hard to see and costly when wrong | checkpoints, specialist review, or no agent at all |
| **Optional gates** | a check skipped "just this once", an agent that disables a failing test | required CI checks the agent can't edit; agents propose, never merge |

Some work shouldn't be generated at all, or only drafted for a named specialist to
review against a named risk: cryptographic primitives and token schemes (use audited
libraries), regulated outputs (financial, medical, privacy decisions), the placement
of security boundaries, secret handling, and the final production data migration. Mark
those areas in the repository so the rule is visible to agents and enforced by review
routing, and revisit the list as tools improve.

## Try it

**Trailers are already in git.** In a scratch repository, write two commits the way
lineage expects and read the links back:

```bash
cd "$(mktemp -d)" && git init -q
git config user.email dev@example.com && git config user.name dev
mkdir -p prompts && echo "Audit entries carry every field." > prompts/house-rules.md
git add . && git commit -q -m "House rules" -m "Intent: prompts/house-rules.md"
echo 'package audit' > audit.go && git add audit.go
git commit -q -m "Record override tickets" --trailer "Task: TASK-5" --trailer "Intent: specs/deploy-freeze/tasks.md"
git log --format='%h %s | task=%(trailers:key=Task,valueonly) intent=%(trailers:key=Intent,valueonly)'
git log --oneline -- prompts/      # every change to standing intent, bisectable
```

You should see each commit with its task and intent (an empty `task=` for the house-rules
commit, which is exactly what makes it hard to find later). `git commit --trailer` needs
git 2.32 or later.

**Read a spec as a scheduler would.** After `./setup.sh` in `challenge/`, open
`work/spec.md`. Draw the task graph on paper, mark the checkpoint, and work out by hand
which tasks two agents could run at each moment if nobody approves the checkpoint. Then
answer: which criterion is covered by a task nobody may start yet?

**Write one EARS requirement** for a feature you know (say, a rate limit), with two
acceptance criteria that each name a test. If you can't name the test, the criterion
isn't finished.

## Common mistakes

- **Naming the how in the what.** "Use Redis for the rate limiter" in requirements
  fixes the design before anyone reviewed it.
- **Letting the agent write the acceptance criteria.** They are the intent; the agent
  then satisfies whatever it wrote.
- **A spec tool without tests behind it.** A tool that organises how specs are written
  doesn't enforce them; the agent meets the wording while the structure erodes.
- **Validating shapes but not the graph.** A schema-valid task file with a cycle or a
  dependency on a task that doesn't exist fails during the run, expensively.
- **Self-review.** "Now review your change" in the same session produces approval, not
  review.
- **A reviewer agent with authority.** One that can approve, merge or edit the tests is a
  single point of capture.
- **Committing every prompt.** A `prompts/` folder full of throwaway instructions is
  context rot in a new place; promote only what's load-bearing.
- **Model aliases.** "latest" changes the interpreter of every prompt with no diff in
  the repository.

## Check yourself

1. Why is a bug-fix spec's "must not change" section written before the fix?
2. A spec validates against its schema, yet the run deadlocks. What did the schema not
   check, and what would?
3. Why does the reviewer agent get the diff and the rules but not the author's
   conversation?
4. Ten agents work a feature in parallel and lead time barely moves. Where did the time
   go?
5. A criterion's test passes in a commit that has no task or intent trailer. Should that
   count as the criterion being satisfied? Why or why not?
6. Every code diff in a regression's history looks correct. Where do you look next?

<details>
<summary>Answers</summary>

1. It is a regression contract that limits how far the fix may reach. Written after,
   it describes whatever the fix happened to do; written before, it can fail the fix,
   and it gives the agent a boundary while it works.
2. Graph properties: cycles and references to undefined tasks. A graph check before the
   run (strongly connected components for cycles, a lookup for every reference) fails
   in milliseconds with the tasks named.
3. Separate context is what makes it independent. With the author's reasoning it
   inherits the author's blind spots and tends to confirm the choices it is meant to
   question. It also needs a separate objective (find violations) and a separate
   runtime (a required CI check).
4. In the serial parts: review, merge and the required gate (Amdahl's law), plus any
   checkpoint waiting for a person. More agents grow the review queue; bound
   parallelism and shrink the review load per change instead.
5. No. Nothing links that change to the intent the criterion belongs to, so you can't
   tell which instruction produced it, or review it against the task. It shows up as an
   untraced commit; the criterion is satisfied only when a commit for a covering task
   passes the test.
6. In the intent history: the spec, the standing prompts and house rules, and the
   pinned model version. A changed instruction or interpreter produces faithful code
   from the wrong intent, which code review can't see.

</details>

## Further reading

- *Vibe Coding Architecture at Scale* (Isberg), as numbered in the reading notes:
  section 19 (ch. 7, spec-driven development: the constitution, requirements, design
  and tasks with review gates, bug-fix specs, specification by example, contracts as
  generation input and drift test), section 20 (ch. 8, the gated spec loop in practice
  and why the shape outlasts the tool), section 23 (ch. 9, a spec-native IDE: EARS
  requirements, steering files, hooks as feedback rather than enforcement), section 24
  (ch. 10, the spec as an executable DAG validated before any model runs), section 26
  (ch. 11b, the risk asymmetry test and what not to generate), section 43 (ch. 20b,
  tests that pass for the wrong reason), section 46 (ch. 21, enforcers outside agents'
  write scope, agents propose and never merge), section 47 (ch. 21b, isolating
  parallel agents), section 48 (ch. 22, adversarial review pipelines), section 49
  (ch. 23, prompt lineage and pinning the model), section 52 (ch. 24b, anti-patterns).
- *The AI-Powered Developer* (Crocker): ch. 3 (requirements and design documents
  before code, and checking generated designs), ch. 6 (generated tests, mocks and
  behaviour scenarios, and why coverage isn't correctness), ch. 9 (how an
  underspecified prompt produces a "wrong" answer).
- EARS: Mavin et al., "Easy Approach to Requirements Syntax (EARS)", IEEE RE 2009.
- Git: [git-interpret-trailers](https://git-scm.com/docs/git-interpret-trailers),
  [git-worktree](https://git-scm.com/docs/git-worktree), and the `%(trailers)` placeholder
  in [git-log pretty formats](https://git-scm.com/docs/pretty-formats).
- Tarjan, "Depth-first search and linear graph algorithms" (1972), for strongly
  connected components.
- Module 10 [l01](../../10-cicd-gitops/l01-pipeline-design/) (required checks and
  pipeline design) and module 11 [l03](../../11-devsecops/l03-supply-chain/)
  (provenance and attestations).
