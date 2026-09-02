# AGENTS.md

Single source of truth for every agent on this repo. Codex reads it natively;
Claude Code reaches it through a one-line `CLAUDE.md` containing `@AGENTS.md` —
a pointer, not a second memory file. Verified on Claude Code 2.1.231: a bare
`AGENTS.md` with no `CLAUDE.md` beside it is **not** loaded, so keep the pointer.

**Never write project instructions anywhere but here.** Not in `CLAUDE.md`, not
in `.codex/AGENTS.md`, not in `GEMINI.md` — those are one-line pointers or
nothing at all. One file, no drift.

Replace the `<…>` placeholders when this skeleton is cloned into a real project.

## Project

- **Stack**: `<language / framework>`
- **Package manager**: `<pnpm | uv | cargo | go | …>`
- **Entry points**: `<where the app starts>`

## Setup

Start a project with a template copy, not a clone — a copy begins with one
commit, a clone carries this skeleton's own history into every project:

```bash
gh repo create <org>/<name> --template OSS-Ventures/oss-skeleton --private --clone
```

Once per clone, before anything else:

```bash
git config core.hooksPath .githooks
make doctor                       # says what is still missing, and exits 1
```

This activates the protected-branch guard (`.githooks/`), which is what actually
stops a commit or push landing on `main`. It is **not** installed by cloning —
Git ignores repo hooks until `core.hooksPath` points at them, so a fresh clone is
unprotected until someone runs that line. Verify with
`bash .githooks/protected-branches.test.sh`.

Then the Codex CLI, which this repo depends on directly — there is no plugin
between the two any more:

```bash
codex --version   # must be >= the floor .claude/bin/codex-run enforces (0.146.0)
codex login       # if `codex doctor` reports auth is not configured
```

`codex-run` refuses rather than guesses below that floor: the flags and event
names it pins are a 0.146.0 contract, and `docs/codex.md` lists what silently
changes shape when they are wrong. `codex doctor` is the fastest way to see auth,
sandbox and effective config in one place.

**`make doctor` is the check that a clone is actually set up**, and it exists
because every guard in this repo fails open. A missing `jq` disables every
`.claude/hooks` guard silently; a `core.hooksPath` nobody set leaves `main`
unprotected while every rule in this file still says it is guarded. A guard that
fails open needs something that notices, or its failure mode is
indistinguishable from working. `✗` lines are blocking and exit 1; `·` lines are
informational.

It asks `codex-run check` rather than `command -v codex`, so the answer is the
launcher's own version floor and cannot drift from it — a CLI that is present
and too old fails every later run, which is not "set up".

Then the code index that pipeline step 0 sends you to:

```bash
codegraph install   # once per machine — wires the MCP server into Claude Code, Codex, Cursor
codegraph init      # once per clone — creates .codegraph/ and builds the graph
```

Two separate steps, and the first indexes nothing: `install` only writes agent
config, `init` builds the graph. A file watcher then keeps it current, so there
is no re-index command. `.codegraph/` is gitignored — per-clone, never committed
— and `init` is worth running once the clone has real code in it, not before.

### Install ECC — recommended, once per machine

[ECC](https://github.com/affaan-m/ECC) is the agent harness this skeleton assumes
around it: agents, skills, commands and language rule packs. The pipeline works
without it; it works better with it.

```bash
npx ecc-universal setup      # guided; handles the plugin install and updates
```

**One install method, never two.** ECC's own documentation says *"Do not stack
install methods"* — the plugin path and `./install.sh` place files in different
locations, and stacking them leaves two copies that drift. Install **only** from
the official repository or npm package: the project warns that *"third-party
re-uploads and unofficial mirrors are not maintained or reviewed by the project
and may contain malware"*.

It installs **per machine**, into `~/.claude/`, not into the clone. So a fresh
clone of this skeleton does not bring it, and this line is a recommendation to
the human rather than a step an agent can complete.

**What it costs, stated plainly because it is real:** ECC ships rule packs into
`~/.claude/rules/ecc/`, a second place project-shaped instructions live. Two
copies of one rule file have been observed contradicting each other on a
checkable fact (`docs/decisions.md`). So: **keep one rules directory, delete the
other**, and when ECC's guidance and this `AGENTS.md` disagree, **this file
wins** — it is the one that describes *this* project.

ECC also ships an agent named `code-reviewer`; this repo's is **`oss-reviewer`**,
renamed after the two collided, and it is tuned to this file's conventions and
severity vocabulary. Do not substitute ECC's for it.

**A clone's first agent file needs `/reload-skills` or a new session before it
can be spawned** — the sub-agents docs' file watcher covers only directories that
existed at session start. Edits to a file it already covers are live in
seconds.

Then: `<install deps>`, `<start services>`, `<seed data>`.

## Docs map

Reference detail lives in `docs/`. `AGENTS.md` stays lean and points here — if a
section of this file is growing into reference material, it belongs in a doc.

| Doc | Covers |
| --- | ------ |
| `docs/codex.md` | Codex CLI behaviour, the launcher's contract, the plan gate's two legs |
| `docs/decisions.md` | What was tried, what replaced it, why — the history this file does not carry |
| `<docs/architecture.md>` | `<layout, layering, the wiring convention>` |
| `<docs/data-model.md>` | `<entities, invariants>` |
| `<docs/infrastructure.md>` | `<what is managed where, deploy contract, rollback>` |

**A decision that cost something to learn goes in `docs/decisions.md`**, not into
a paragraph here explaining what an earlier version got wrong. This file tells an
agent what to do; a reader who wants to know why a rule has its shape goes there.
That split is what keeps this file readable as it accumulates rules.

## LLM Docs

**Fetch and read the relevant URL before working with that library.** Your memory
of a library's API is unreliable and silently out of date; the `llms.txt` costs
one fetch and settles it. Fill this in per project — an empty table means every
library task starts with a guess.

| Library | URL | Notes |
| ------- | --- | ----- |
| `<Library>` | `<https://…/llms.txt>` | Index only |
| `<Library>` | `<https://…/llms-full.txt>` | Full docs — deep reference |
| Claude Code | https://code.claude.com/docs/llms.txt | CLI, agents, hooks, MCP |

For a framework whose docs are large and version-sensitive, embed or link its
docs index here and search it before the task, rather than trusting recall.

## Pipeline

The end-to-end path for any non-trivial change. Each step links to its detail
section below; do not re-derive the rules here.

### 0. Research & reuse

Before writing anything new:

- **Search this repo first** — **CodeGraph** is the code index (§ Setup). Ask it
  before you grep: `codegraph explore "<question>"` for an area, `codegraph node
  <symbol>` for one symbol's source and call trail, `codegraph impact <symbol>`
  before you change a signature. Grep and read are the fallback, not the opening
  move. Its payoff is a dense answer that then *stays* in the window, so on a
  narrow question in a long session, grep is still the cheaper tool.
- **Read the library's own docs** — § LLM Docs above, for the version this repo
  pins, not from memory. Confirm behavior via Context7 or the vendor's primary
  docs.
- **Scan for an existing implementation** — `gh search repos`, `gh search code`,
  and the package registry (`<npm | PyPI | crates.io | pkg.go.dev | …>`).

Prefer adopting or porting a proven approach over net-new code. Say what you
found and why you did or did not use it.

### 1. Spec

Brainstorm, then plan mode. The plan is challenged by Codex before it reaches you
(§ Plan challenge) — that is automatic, not optional. Get sign-off before writing
non-trivial code.

**A medium or large feature gets a GitHub issue once signed off — that is where
its plan lives.** A fix or a small feature does not: its PR body is the whole
record, and an issue that only restates one PR is a second place to keep in sync.

Open one when any of these holds, decided at plan time, before a diff exists:

- the work will span **more than one PR**;
- the plan carries **decisions or rejected objections** worth reading later;
- it changes a **convention, a public interface, or infrastructure**.

Otherwise skip it and say so in the PR. Under all three, the three mandatory
sections of step 9 already carry what the issue would have held.

```bash
gh issue create --title "<what is being built>" --body-file <file>
```

`--body-file`, never inline `--body` — and English then French in the body, both
as step 9 spells out.

**The issue body carries an ordered task checklist.** GitHub renders `- [ ]` and
counts it, so progress is visible on the issue itself without a status comment
nobody writes:

```markdown
## Tasks
- [ ] <one commit or one PR of work>
- [ ] <the next one, in the order they must happen>
```

Three rules, and they are what stop this becoming ceremony:

- **A task is the size of a commit or a PR**, never the size of a thought. If a
  task cannot be finished and merged on its own, it is a heading, not a task.
- **Tick it when it is merged**, not when it is written. A checklist ticked at
  write time tracks intent, and intent is the one thing nobody needed recording.
- **Do not decompose a small feature.** A change that did not warrant an issue
  does not warrant a checklist; twelve tasks on a two-hour change is the failure
  mode this borrows *from*, not the reason to borrow it.

Reorder or add tasks as the work teaches you things. Do not delete one that
turned out unnecessary — strike it (`- [x] ~~…~~ not needed: <why>`), because the
thing you decided against is the part a reader six months out cannot reconstruct.

**Neither plans nor specs are ever committed to this repo.** The plan file is
scratch, outside the tree (`~/.claude/plans/…`): a committed plan rots the moment
the code diverges from it, silently, because nothing type-checks a plan. The
issue is the durable record, and it carries the discussion and a number the PRs
point at.

The body carries the agreed plan **and the Codex objections you rejected, with
why** — the most useful thing in the issue six months later, and the first thing
a plan file loses. If the plan changes materially after sign-off, comment on the
issue rather than editing it into agreement with what you ended up doing.

**Always branch. Never commit to `main`.** Use a worktree only when you need
isolation, and only under `<repo-root>/worktrees/<name>` — never `/tmp`, never
`~/.worktrees`. Copy the gitignored env files in at creation (`cp .env
<worktree>/`): a worktree without them silently binds default ports, and you
debug the wrong process. Run every command from inside it, and **hand the
developer the absolute path**: `cd /abs/path/to/worktree && …`.

### 2. Build

Implement the whole slice in one batch, not drip-fed micro-diffs. Follow § TDD
and § Conventions, plus this project's own:
`<domain layering, seeding rules, i18n locales, config module, …>`.

### 3. Verify locally — the fast loop

Run **the individual targets you are touching** — `make test`, `make lint`,
`make types` — to fail before spending a review pass on code that does not build.

**Not `make all`.** That runs exactly once per commit, at step 7, on the tree
being committed. Running the whole gate here buys nothing: steps 4 to 6 change
the tree afterwards, so this run would be superseded before it mattered, and a
gate people run three times per commit is a gate people start skipping.

**Assume CI gates nothing until you have read the workflow files and confirmed
otherwise** — jobs gated on a label, on a branch, or on a path filter do not run
on your PR, and a suite that exists is not a suite that ran. State what actually
gates this change: `<which workflow, which trigger, what it skips>`.

### 4. Update docs

Rewrite the affected section as a clean whole — no dated changelog, no "as of
today" notes. Conventions go in `AGENTS.md`, reference and state in `docs/*`.
Docs land in the same commit as the code.

### 5. Code review

Spawn the `oss-reviewer` sub-agent (`.claude/agents/oss-reviewer.md`) on
**all** modified files, docs included.
Challenge each finding against the real code and apply only what survives — false
positives are common. Detail in § Review cycle.

### 6. Fix

Address the surviving Must Fix / Should Fix, update docs for any resulting
behavior change, then re-review **only if the fixes touched production code**
(§ Review cycle). Three cycles maximum.

### 7. Commit

**Run `make all` first, on the tree you are about to commit** (§ Gate). This is
the run of record, not the one from step 3 — docs and review fixes have landed
since, and a gate that passed on a different tree has verified a different
change. Report what it printed.

Commit on the feature branch — **never on `main`**. Stage explicit paths, never
`git add -A`. Never `--no-verify`: the hooks are the point. Conventional-commit
format; for a multi-line message write it to a temp file and use
`git commit -F <file>` rather than stacking `-m` flags. No attribution trailer,
no issue-reference footer.

### 8. Push

Push the feature branch directly: `git push -u origin <branch>`. `.githooks/pre-push`
blocks pushes to `main`/`master`/`develop` (§ Hooks) — changes land via a PR.
That guard is inert until `core.hooksPath` is set, so § Setup is not optional.

### 9. PR

`gh pr create --body-file <file>` — never inline `--body` for anything
multi-line.

**Issue and PR bodies are written in English, then French.** Both, in that
order, in the same body — separated by a flagged heading so a reader can jump
straight to theirs:

```markdown
## 🇬🇧 English

…

## 🇫🇷 Français

…
```

English first, and the French is a **translation, not a summary**: a body whose
two halves disagree about what was decided is worse than a body in one language.
Titles stay English-only — they live in lists, where a bilingual title is
unreadable.

**Three sections are required**, in both languages, after the description:

| English | Français | Holds |
| ------- | -------- | ----- |
| `## Next steps` | `## Prochaines étapes` | What is not done, and who does it next |
| `## What you need to know` | `## Ce qu'il faut savoir` | What the reader would otherwise find out the hard way |
| `## Limitations` | `## Limitations` | What this does not do, what was not verified, what is known broken |

These three are mandatory because they are the three a writer drops first: by the
time the work is done they read as admissions rather than as content, and the
person they were for is the one who merges without them and finds out later.

**"None" is a valid answer, and it is written out** — an absent heading is
ambiguous between "nothing to say" and "forgot". `## Limitations` is the one to
keep honest: anything not covered, and anything claimed but not verified, belongs
there rather than in a sentence phrased to survive a skim.

**A PR that has an issue links it**, in its body — and a fix or small feature
that never needed one (step 1) links nothing and says so in a line:

- `Closes #<n>` on the PR that finishes the plan.
- `Refs #<n>` on a PR that only advances it. `Closes` on a partial PR shuts the
  record while the work is half done, and the PRs that follow have nothing left
  to hang off.

The link goes in the **PR body, not the commit message** — step 7 still forbids
an issue-reference footer, and the two rules are one decision, not a
contradiction. Commits describe a change, the PR describes the work, the issue
holds the plan. Keeping them separate is what lets a commit be cherry-picked or
reverted without dragging a stale issue number into a history where it means
nothing.

### 10. Land

**A merged PR whose plan is delivered leaves no open issue.** The issue is the
record that the work landed; leaving it open says the opposite.

Half of this is automatic and half is not, which is the whole reason the step
exists:

- `Closes #<n>` — GitHub closes the issue itself when the PR merges into the
  default branch. Nothing to do.
- `Refs #<n>` — closes nothing, by design. So after that merge, **look at the
  issue and decide**: fully delivered → close it; work remaining → leave it open
  and say what is left.

Either way, **close it with a comment**, never silently:

```bash
gh issue close <n> --comment "$(cat <file>)"
```

One short paragraph: what landed, which PRs delivered it, and anything the plan
promised that was dropped or deferred — with the reason. An issue that closes
without a word ends the record mid-sentence, and the plan it held is exactly what
the next reader came for.

Two failures, opposite and both easy: **closing an issue a merge only partly
delivered**, because a PR merging feels like finishing; and **leaving a delivered
issue open** because the interesting part is over. Read the issue against what
actually shipped, not against how done the work feels.

## Gate

**`make all` is the gate.** One target, in every project, that replays what CI
replays. Fill it in first — an unrun gate reported as green is the failure this
repo cares most about preventing.

| Step     | Command                        |
| -------- | ------------------------------ |
| Lint     | `<lint cmd>`                   |
| Types    | `<typecheck cmd>`              |
| Tests    | `<test cmd>`                   |
| Coverage | `<coverage cmd>`               |
| IaC      | `<fmt -check + validate>`      |
| Harness  | `make harness` — the guard suites, filled in already |
| Setup    | `make doctor` — not part of the gate; see § Setup |
| **All**  | **`make all`** — the rows above except `Tests`, in parallel |

`Tests` is absent from `make all` on purpose: `Coverage` runs the same suite with
the threshold attached, so listing both would run it twice. `Tests` is for the
tight loop of step 3, where the coverage pass is dead weight.

The individual rows are for the tight loop while writing; `make all` is what
authorises a commit.

**`make all` runs once per commit, at step 7.** Not at step 3, not after each
review fix. Once, on the tree being committed — that is the only run whose result
means anything, and every extra one costs the same minutes while proving nothing
new. A gate run three times per commit is a gate people start skipping, and then
the flag they reach for is the one `dangerous-actions-blocker.sh` exists to
refuse.

A second commit gets a second run. That is not the gate running twice; that is
two commits.

**Everything that can run at once does.** The gate runs once per commit, so the
only thing left worth optimising is how long that once takes. `make all` recurses
with `-j`, so the parallelism is the default rather than a flag someone has to
remember (the measurement is in `docs/decisions.md`).

Move a target out of `PARALLEL` in the `Makefile` the moment it contends for a
real resource — a fixed port, a test database, a shared build directory, a
lockfile. Two targets writing the same path do not fail cleanly; they fail
intermittently, and an intermittent gate is worse than a slow one.

A parallel failure prints **every** broken target rather than stopping at the
first, which is what you want from a gate. The cost is interleaved output:
`--output-sync` arrived in GNU make 4.0 and macOS ships 3.81, so the `Makefile`
detects it and uses it when present. `brew install make && gmake all` is how to
get readable parallel output on a Mac.

The `Makefile` ships with every **placeholder** target failing until it is
filled in, and `make all` on a fresh clone is red on purpose. A gate that passes
because nobody wrote it yet is exactly the "unrun gate reported as green" above,
and a red one is the correct answer to "is this project's gate ready?".
`harness` is the one target that needs no filling in — it runs this repo's own
guard suites — so it is green from the first copy.

**CI calls `make all` too.** Not a job that happens to run the same tools — the
same target, so the two cannot drift. A CI config that re-lists the steps will
disagree with the Makefile eventually, and it will disagree silently, in the
direction of CI being greener than your machine. `.github/workflows/gate.yml`
ships with two jobs, `make harness` and `make all`, and names no tool of its own.

The second **skips itself while the gate is unfilled**, and says so in the job
summary. It asks `make gate-ready`, which is true when every target `all` runs
has a real command — so a project that fills them in starts being gated with no
edit to the workflow. A permanently red check is not a stricter gate, it is a
check people learn to scroll past, which is the same failure as an unrun gate
reported as green. `make harness` is green from the first copy and is the one
that carries a signal until then.

**The run that counts is the one covering the commit.** A gate that passed before
docs were written, before review fixes landed, or before a rebase, has verified a
tree that no longer exists. Step 3 is the fast loop; step 7 is the run of record,
and it happens on exactly what is staged.

Report what the gate printed, including the coverage number. Never assume it
passed, never report a fix whose gate you did not run.

**`make all` deliberately does not live in a Git hook.** It could — `pre-commit`
would make it unskippable — and that is the trap: a full CI replay on every
commit makes committing slow, and a slow guard is the one people reach past. The
flag they reach for is exactly what `dangerous-actions-blocker.sh` spends its
effort refusing. So the Git hooks stay fast and mechanical (branch protection
only), and the gate is a discipline the pipeline states rather than a wall the
tooling builds. If that discipline turns out to fail in practice, the fix is a CI
job that blocks the merge, not a slower commit.

## TDD — 80% coverage, enforced

Non-negotiable, and enforced by the runner's own threshold rather than by
inspection, so a drop fails the gate instead of being noticed later.

1. **RED** — write the failing test first, run it, watch it fail.
2. **GREEN** — the smallest implementation that passes.
3. **REFACTOR** — clean up with the test still green.

Rules:

- Any behavioral change ships with a test that fails before the fix and passes
  after. A fix with no failing test first is a guess.
- Coverage floor is **80%** (lines and branches), configured in the test runner
  so CI enforces it: `<vitest coverage.thresholds | pytest --cov-fail-under=80 |
  go test -coverprofile + threshold check | …>`.
- Never weaken a test, delete an assertion, or soften a guard to make the gate
  pass. That is the fix inverted.
- Tests are hermetic: no real network, no real model calls, no shared mutable
  state between tests. A test that *can* reach a live service is non-hermetic
  even if today's fixture happens to keep it unreachable.
- Coverage is a floor, not a target. 80% of meaningless assertions is 0%.

## Conventions

- Immutability by default: return new values, do not mutate inputs.
- Files stay focused (~400 lines, 800 hard max); organize by feature, not by type.
- Errors handled explicitly at every level — never silently swallowed.
- Validate at system boundaries (user input, API responses, file content).
- No secrets in source. Config through one typed module, never scattered
  `process.env` / `os.environ` reads.
- **A comment that restates a rule owned by a named constant or function points to
  it — it never paraphrases it.** `see IDENTITY_FACTORS` cannot be wrong and cannot
  drift; a paraphrase does both the moment that constant changes, silently, because
  nothing type-checks a sentence. This is what makes the docs-only stop in § Review
  cycle cheap: a pointer needs no reviewer.
- **A sentence asserting a measured fact is a claim, and is verified like code.**
  Every figure in a doc and every "because X" in a comment is checked against the
  thing it cites *before* it is written — the review may deliberately not run on it.
  Name the population a number was measured over and the instrument that produced
  it; the common failure is a statistic that is true of some population and not of
  the one the sentence is about. For a **figure quoted in this file**, that means
  carrying the command that produced it, re-runnable verbatim, or not quoting the
  figure. Provenance, not proof — a command can be pasted without being run, and a
  figure so decorated carries more authority than a bare one — but it leaves a
  population somebody else can inspect and re-derive.
- Conventional commit types: `feat:`, `fix:`, `refactor:`, `docs:`, `test:`,
  `chore:`, `perf:`, `ci:`. Git rules live in pipeline step 7.

## Infrastructure — Terraform, no exceptions

**Every piece of infrastructure is code in `terraform/`.** If it exists in the
cloud and nobody can point to the file that declares it, that is a bug, not a
shortcut. This covers compute, jobs and schedules, registries, buckets,
databases, secret *containers*, networking, IAM, DNS, and alerting.

### Ownership split

| Owner | Owns |
| ----- | ---- |
| **Terraform** | The resource shell: env vars, secret mounts, scaling, CPU/memory, concurrency, timeouts, ports, runtime identity, IAM bindings, schedules, alerts |
| **CI** | The artifact only: build the image, push it, point the existing resource at the new tag |

Nothing else. A pipeline that *creates* or *reconfigures* a resource has taken
over Terraform's job.

### Never mutate a managed resource imperatively

No console clicks, and no imperative CLI call that changes configuration —
`--set-env-vars`, `--set-secrets`, `--update-*`, `--scale`, or the AWS/Azure
equivalents — against something Terraform manages.

This is the failure worth naming: it **works the first time**, which is exactly
why it gets repeated. The state file no longer matches reality, nothing
complains, and the next apply silently reverts it — days later, in production,
with no obvious cause and a diff nobody connects to the incident. Deploying a new
image tag is the one imperative call that is fine, because the tag is CI's to
own.

### Commands

| Command | Rule |
| ------- | ---- |
| `plan`, `validate`, `fmt` | Free — run them, and run `plan` before proposing any change |
| `apply` | **Only when the human explicitly asks.** Never on your own initiative, whatever else § Codex allows — this one mutates real infrastructure |
| `destroy`, `state rm/mv/push` | Confirm the exact target with the human first, then run |

`fmt` and `validate` belong in the gate. State files are never committed and
never hand-edited — the `state` subcommands exist for that.

### Drift and exceptions

A plan showing changes nobody made is **drift**. Report it with the diff; do not
quietly apply it away — the reason it drifted usually matters more than the
drift.

Anything deliberately left unmanaged (per-PR preview environments are the common
case) is named in `docs/infrastructure.md` with the reason it is an exception. An
unmanaged resource nobody wrote down is indistinguishable from one somebody
forgot.

## Sub-agents

Who runs which phase of the pipeline. Say which you picked when it is not obvious
from the task.

| Phase | Runs on | Note |
| ----- | ------- | ---- |
| Research & fan-out (step 0) | **Sonnet**, `medium` effort | `Agent` tool `model: "sonnet"` |
| Spec & plan (step 1) | **Fable** — `claude-fable-5-1` | Including the specs the plan rests on |
| Build (step 2) | **an Opus sub-agent**, by default | Delegated, not done inline |
| Code review (step 5) | `oss-reviewer` on **Opus** (pinned in its frontmatter), driven by the main agent | The reviewer is a sub-agent; the judgement is not |

**Fan-out is cheap on purpose.** Searching a tree, listing call sites,
summarising a file: the cheaper model is the default because nothing in that work
has been *shown* to need the dearer one. That is a cost policy, deliberately not
a claim about what Opus would return — no benchmark backs one, and § Conventions
would want the population and the instrument if it did.

**Build is delegated.** An Opus sub-agent implements the slice; the main agent
holds the plan, the diff and the decisions. Keeping the implementer separate from
the reviewer is half the point, and the review row below is the other half. Skip
the delegation for a one-line or purely mechanical edit, where the handoff costs
more than the work.

**The review runs in a sub-agent; the judgement around it does not.** Step 5
spawns `oss-reviewer`, so of course that part is delegated — what stays with the
main agent is everything the sub-agent must not decide:

- **which depth** — ordinary cycle or `full-review`;
- **which findings survive** — every one is a claim to verify against the real
  code, and a reviewer is a bad judge of its own claim;
- **whether another cycle is owed** (§ Review cycle).

Two things follow. The agent that *built* the slice is never the agent that
reviews it — that is half the reason step 2 is delegated at all. And no sub-agent
decides how hard its own work gets looked at, because that is the same
self-classification § Review cycle already refuses when it says to read the
re-review decision off the shape of the diff rather than off the fixer's account
of their own fix.

- **Ordinary review cycle** (§ Review cycle) — the default, for a small change.
- **`full-review`** — three doors, all listed in § full-review: the user asked,
  the diff crosses the threshold there, or your own judgement says the change
  warrants it (a key feature, a critical debug). None needs per-change
  permission; the third one names its reason in the report.

### What is not worth delegating

**Delegate work whose output is the work. Do not delegate work whose output is a
claim about work.**

That line settles the two cases people reach for next, and the answer is no to
both:

- **Git — commits, pushes, PRs.** The mechanics are three commands; the work is
  the *message*, and the message needs why-this-change, what-was-rejected, and
  what the gate printed. Handing that context to a sub-agent costs more than
  writing the message with it. Worse, an agent that commits is an agent that no
  longer knows what it landed. The guards catch bulk staging and hook bypasses
  (§ Hooks); nothing catches a hollow message.
- **Tests.** *Writing* them is the build — RED before GREEN — so they are already
  inside step 2 and cannot leave it. *Running* the gate is one command, and
  *debugging* a failure is reasoning-bound. What a sub-agent adds in between is a
  paraphrase of the gate output, and a paraphrase is exactly how "the gate
  passed" gets reported by someone who did not watch it pass — the failure
  § Gate names first.

A delegation boundary is a place claims get copied across, and every copy is a
chance for the claim to outrun the thing it describes — the rule § Conventions
already applies to prose and § Gate to tests.

The exception, and it is a real one: **bulk mechanical git with no narrative** —
"which of these thirty PRs are green", "rebase these twelve branches". There is
no claim in that, so it is ordinary fan-out and belongs on Sonnet like the rest
of step 0.

## Review cycle

Driven directly, not through a slash command: implement → update docs → run the
gate → spawn the **oss-reviewer** sub-agent on the complete diff → challenge its
findings against the real code → fix what survives → gate on the way to the
commit (step 7, once — § Gate).

**Re-review only if the fixes touched real code.** Look at what the fix commit
actually changed:

- Docs, comments, or a brand-new test file → **stop.** Nothing a reviewer reads
  has changed in a way that can hide a defect; a second pass there invents work.
- Any production source file, **or any edit to a line of an existing test or
  fixture** → **one more cycle** on the new diff. New code is unreviewed code, and
  a fix is exactly where a regression gets introduced.

Read that off the shape of the diff, never off your own reading of your own fix.
The classic bad fix is a weakened assertion — production behaviour wearing a test
costume — and "weakened or merely adjusted?" is a judgement the fixer makes about
its own work. So it is not asked for: touching an existing test line buys the
pass whatever the intent, and only a wholly new test file is free.

Three cycles maximum, and stop earlier the moment a cycle produces no surviving
finding. Say which branch you took and why — "fixes were tests only, no
re-review" is a reportable decision, not a silent skip.

The stop is deliberate and it has a price: a false sentence in a comment or a doc
ships and lives until somebody reads it. Paying it down belongs upstream — the two
prose rules in § Conventions — not in extra cycles. `docs/decisions.md` carries the
run that showed why: three cycles, findings in prose only, each one an error the
previous cycle's own fix had introduced.

Every finding is a claim to verify, not an instruction to execute. Read the cited
code before accepting anything. Never accept a finding whose fix is to weaken a
test, delete an assertion, or soften a guard — that is the fix inverted.

## Codex

Codex reads this same `AGENTS.md`. It needs no plugin: the `codex` CLI is a hard
dependency (§ Setup) and **`.claude/bin/codex-run` is the only way this repo
calls it** — never `codex exec` directly, whose flags have six ways of silently
doing something other than what they look like. `docs/codex.md` is the
reference: config layering, the trap table, the launcher's contract, the plan
gate's two legs, and the permission split.

**Codex may be invoked on your own initiative** — no human authorisation needed.
Reach for it when a second, differently-wrong model earns its cost: challenging a
plan (mandatory, below), refuting review findings, or a second opinion on
something you are not sure about.

```bash
.claude/bin/codex-run review --base main      # the built-in reviewer, scoped
.claude/bin/codex-run review --uncommitted    # …against the working tree instead
.claude/bin/codex-run ask "<prompt>"          # free-form, forced read-only
```

Background it through the Bash tool's own background mode. It prints
`thread_id=` and `output=<path>`, and exits non-zero unless the run actually
finished — a thread that opened and died is a reviewer that said nothing, not a
reviewer that found nothing. Review output is prose; do not write a parser
expecting JSON.

**Adversarial review is `ask`, not `review`**: the CLI refuses custom
instructions and a diff scope together, so scope the diff yourself and hand it
over. **Never a sub-agent that shells out to a generic Codex turn for a review** —
a free-form run used as a review loses the diff scope and the verdict, which is
also why this repo does not drive Codex over MCP at all.

`.codex/rules/default.rules` mirrors the allowlist in `.claude/settings.json`.
**Keep the two in sync** — a permission granted on one side and not the other is
a workflow that behaves differently depending on which agent is driving, and
that difference surfaces as a mystery stall. `.codex/` may also carry agent,
command and skill definitions, but **no hooks**: Codex resolves those through its
plugin system, so a project-level `.codex/hooks.json` is silently inert.

### Plan challenge — automatic, every plan

**A plan does not reach the human until Codex has argued against it.** Before
`ExitPlanMode`:

```bash
.claude/bin/codex-run ask "<challenge prompt + full plan text>"
```

Ask it to attack, not to approve: wrong assumptions, constraints missed, a
simpler approach that makes most of the plan unnecessary, what breaks first in
production, what the plan silently decided without saying so.

Objections are **claims, not instructions** — verify each against the real code.
Fold in what survives; list what you rejected and why in the plan itself, so the
human sees the disagreement rather than a plan that quietly absorbed it.

`.claude/hooks/plan-challenge-gate.sh` holds the door: it denies until the
marker names a Codex thread this repo can show actually ran here (`echo
<thread-id> > "$MARKER"`), then consumes it, so the gate denies once per plan and
cannot loop. Two legs — a `codex-run` receipt and the rollout Codex itself wrote
— and both fail-open conditions are in `docs/codex.md`. Read the gate for what it
is: **a stop for a rushed agent, never for a determined one.**

A trivial or purely mechanical plan still gets a challenge: say in the plan that
it was trivial and keep the challenge short. The gate asks for evidence that one
happened, not for a long one.

### full-review

The **`full-review` skill** (`.claude/skills/full-review/`) runs `oss-reviewer`
on Opus and the Codex built-in reviewer concurrently on the same diff, then hands
**each side's findings to the other model to be refuted**. You referee what
survives: every finding verified against the real code, rejections quoted, drops
reported, and the surviving fixes committed and pushed to the PR. The skill is
the procedure; this section is the authority on *when* it runs.

**One pass by default** — the cross-challenge is what a second cycle used to buy.
A second cycle runs only if the fixes touched production code.

It costs two full reviews plus a challenge pass, so it is not the default. **Three
doors:**

- **The user asked** — `/full-review`, or "double review this", "have Codex and
  Opus both look at it" in their own words.
- **The diff crosses the threshold below** — a standing authorisation, written
  here, so no per-change permission is needed.
- **Your judgement** — a key feature, a critical debug, a change whose failure
  would be expensive to discover later. No authorisation needed for this either.
  **Say which door you came through, and for this one say why, in one line.** A
  discretion that has to name its ground stays auditable; a silent one is a blank
  cheque, and the cost lands on the human either way.

Read the threshold off `git diff --stat main...HEAD` rather than off how much
work the change felt like — a number you can check beats a feeling you cannot.
Any one trigger is enough; tune per project:

| Trigger | Default |
| ------- | ------- |
| Production source files changed | ≥ 5 |
| Lines changed in production source | ≥ 200 |
| A new module, subsystem, or public interface | any |
| A change under `terraform/`, `.githooks/`, or `.claude/hooks/` | any |
| `<auth, payments, migrations — whatever this project cannot get wrong>` | any |

Tests, fixtures and docs do not count toward the counts: a large test file is not
a large risk, and counting it would make the threshold trip on exactly the diffs
§ Review cycle says to stop reviewing.

Below every trigger, the ordinary review cycle is the default — but door three is
open, and a small diff in the wrong place is exactly what it is for. What keeps
it honest is the naming, not a prohibition: "full review, door three — this is
the auth path" is a decision the human can overrule next time. "Full review"
with no reason given is the one to distrust.

## Hooks

Three layers, deliberately. The lower a guard sits, the more clients it covers.

**Git — `.githooks/`** (needs `core.hooksPath`, see § Setup). Protected-branch
guard on `pre-commit`, `pre-merge-commit` and `pre-push`. Git enforces it, so it
covers Claude Code, Codex, a plain terminal and an IDE alike. `pre-merge-commit`
is not redundant: Git runs it *instead of* `pre-commit` for a merge and never
falls back, so without it a merge commit onto `main` walks straight through.
Self-test: `bash .githooks/protected-branches.test.sh`.

Known gaps, accepted: cherry-pick, rebase, fast-forward merge, and `--no-verify`
are not caught. A `reference-transaction` hook would catch them, and would also
block a plain `git pull` on `main`. Add it only if those paths become a real
problem.

**Claude Code — `.claude/hooks/`**, registered in `.claude/settings.json`:

| Hook | Event | Does |
| ---- | ----- | ---- |
| `dangerous-actions-blocker.sh` | PreToolUse `Bash\|Edit\|Write` | Blocks destructive commands, publishes, Git-hook bypasses, writes to secret files, writes outside the project. Self-test: `bash .claude/hooks/dangerous-actions-blocker.test.sh` |
| `plan-challenge-gate.sh` | PreToolUse `ExitPlanMode` | Denies until the marker names a Codex thread with both a `codex-run` receipt and a Codex rollout behind it. Self-test: `bash .claude/hooks/plan-challenge-gate.test.sh` |

**A broad allowlist entry needs the guard to cover what it opens.** `Bash(git
fetch:*)` auto-approves every argument, and git runs the value of several
options. Six were reproduced running a command here, not theorised:
`--upload-pack` on a fetch, its abbreviation `--upl`, `-c core.sshCommand` with
an `ssh://` remote, `-c alias.X=!<cmd>`, `-c core.fsmonitor`, and `-c pager.log`.

Two shapes, guarded two different ways:

- **Command-bearing options** — `--upload-pack`, `--receive-pack`, `--exec` —
  matched **by prefix**, because git accepts any unambiguous abbreviation of a
  long option. `--upl` runs the value; `--up` is ambiguous and git rejects it, so
  three characters is the floor. A value carried by `-m`, `--author` and the
  other free-text options is skipped, or the guard fires on its own docs.
- **`git -c <key>=<value>` is an allowlist, not a blocklist.** Only keys that
  cannot name a program pass; anything else is refused with a message to ask.
  That inversion is the fix, and it is here because **three review cycles
  enumerated dangerous keys and all three enumerations were incomplete.** git
  config has too many keys naming a program to list, and a blocklist fails open
  on the one nobody thought of. `-c user.name=x` and `-c color.ui=always` pass;
  `-c http.sslVerify=false` does not, which is the cost.

Two rules this leaves. **Widening a permission and checking that the guard
covers the new surface is one decision, not two** — the permission and the guard
are the same fence. And **when a second review cycle finds the same class again,
change the design rather than extending the list**: that is what turned a
blocklist that failed three times into an allowlist that fails closed.

**Two hooks, and that is the ceiling.** A hook runs a subprocess on every matching
tool call, so one that neither blocks nor decides anything is a tax on every
call. Two were removed for failing that test: a non-blocking nudge that docs
precede review (already pipeline step 4, and it fired on every sub-agent spawn
including ten-second probes), and a formatter that resolved `prettier` and
friends from `PATH` — a globally-installed formatter disagreeing with the version
a project pins is diff churn, which is why its own header said to point it at the
repo's tooling. Formatting belongs in `make lint` or in `.githooks/pre-commit`,
where the project's own pinned tool is what runs. **Add a hook only if it blocks
something or decides something.**

Every one of them **fails open** when `jq` or a required tool is missing. A guard
that bricks the session is worse than the risk it covers, so failure is a
no-op — which also means a silently missing `jq` silently disables them all.
`dangerous-actions-blocker.sh`'s **tokenised** checks additionally need
`python3` and fail open without it, `rm -rf /` included; the two substring lists
still fire, so what the guard keeps without `python3` is its false positives
rather than its true ones. That is worth saying out loud because it is the wrong
half to keep, and it is why the hook now prints a `systemMessage` when `python3`
is absent instead of going quiet — the same for a crash inside the checker. The
suite asserts three commands on a stripped `PATH`.

**A guard that fires on prose fires hardest on whoever is documenting the rule,
and what it teaches is rewording rather than compliance.** That is why every Bash
command is **tokenised**: each check reads the command word and its operands, so
a pattern quoted in a message or a heredoc is not a match, and `rm -rf /tmp/x` is
not `rm -rf /`.

What it refuses: `rm -r` and `chmod -R` on `/`, on the home directory, or on a
first-level directory such as `/usr` — never a subtree, never a bare `*`; `sudo
rm`; `dd` and write redirections onto a disk device, `/dev/mapper` and `/dev/md`
included; `mkfs*`; package publishes; and the Git-hook bypasses, `git -c
core.hooksPath=…` among them. A command carried inside an option value — `env -S
'…'`, `sh -c '…'` — is re-lexed and checked in its own right. Force-push patterns
are deliberately absent: `.githooks/pre-push` refuses every push to a protected
branch, forced or not.

**The next reader should assume a gap remains.** The wrapper and redirect tables
are lists, not a grammar, and all three review cycles found one — `docs/
decisions.md` has the shapes and what each cost to learn. A guard whose parser is
more precise than its predecessor is not automatically stricter: it is stricter
where the parse is right and silent where it is wrong, and nothing announces the
silence.

One **named gap** is deliberate, and the suite asserts it so a future fix has to
update the test rather than discover it: the SQL patterns (`DROP TABLE` and
friends) are still substrings, because they arrive inside a client's argument or
a heredoc where there is no command word to inspect. A commit message mentioning
`DROP TABLE` is therefore still refused; `git commit -F <file>` is the way
through, which step 7 asks for anyway. The fork bomb is a substring too, and
nobody writes that one as prose.

`dangerous-actions-blocker.sh` refuses writes outside the project; widen it with
`ALLOWED_PATHS="/path/a:/path/b"` under `env` in `.claude/settings.json` rather
than editing the script. It deliberately does **not** parse branch names — shell
syntax makes that incomplete by construction, which is why that guard lives in
Git.

**Codex — none.** § Codex says why, and `docs/codex.md` § Permissions has the detail.

## Keeping this file current

Update `AGENTS.md` whenever a change affects how agents work with the project —
new env vars, new commands, new structure, changed conventions. Rewrite the
affected section as a clean whole; docs land in the same commit as the code.
Reference detail belongs in `docs/*`; conventions belong here.

