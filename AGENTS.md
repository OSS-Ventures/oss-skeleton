# AGENTS.md

**This file has two owners.** § Project, right below, is this project's: fill it
in and keep it current. Everything between the `skeleton:begin` and
`skeleton:end` markers is oss-skeleton's: `.skeleton/sync` replaces it on every
update, and `make harness` fails when it was edited here (§ Port the skeleton
into a project). A rule only this project needs goes in § Project or after the
end marker, never inside the block; a fix to a skeleton rule goes upstream.

## Project

Every value the skeleton's rules leave to the project lives here, and only here
— the block below points at this section instead of carrying placeholders.

- **Stack**: `<language / framework>`
- **Package manager**: `<pnpm | uv | cargo | go | …>`
- **Entry points**: `<where the app starts>`
- **Setup**: `<install deps>`, `<start services>`, `<seed data>`
- **Package registry** (pipeline step 0): `<npm | PyPI | crates.io | pkg.go.dev | …>`
- **Per-lot overrides** (pipeline step 1): `<PORT, DATABASE_URL / schema, cache prefix, fixture dir, …>`
- **Build conventions** (pipeline step 2): `<domain layering, seeding rules, i18n locales, config module, …>`
- **What CI gates** (pipeline step 3): `<which workflow, which trigger, what it skips>`
- **Coverage threshold** (§ TDD): `<vitest coverage.thresholds | pytest --cov-fail-under=80 | go test -coverprofile + threshold check | …>`
- **Cannot get wrong** (§ full-review threshold): `<auth, payments, migrations — whatever this project cannot get wrong>`
- **Decisions doc**: `<docs/history/>` — this project's history, one file per decision with the directory listing as the index, under the rule in § Docs map
- **Infrastructure doc**: `<docs/infrastructure.md>` — what is managed where, the deploy contract, rollback, and every resource deliberately left out of Terraform
- **Operational gotchas**: `<docs/operational-gotchas.md>` — states that look green while broken (a gate passing over skipped tests, a stale cache, a service that answers but is misconfigured), each with how to notice it and the remedy
- **E2E suite**: `<command, where it runs (CI job or nightly), and its quarantine list>`
- **Spec checker**: `<what .skeleton/project-spec-check enforces on a lot body, e.g. How-to-test steps parse; "none" while it checks nothing>`
- **Demo data**: `<the seed command and the data How-to-test steps run against>`

The docs named here and in the table below are examples and do not exist in a fresh copy: create each doc the project needs, and delete the rows and fields it does not.

### Project docs

| Doc | Covers |
| --- | ------ |
| `<docs/architecture.md>` | `<layout, layering, the wiring convention>` |
| `<docs/data-model.md>` | `<entities, invariants>` |
| `<docs/infrastructure.md>` | `<what is managed where, deploy contract, rollback>` |

### Project libraries

Read under § LLM Docs' rule: fetch before working with the library.

| Library | URL | Notes |
| ------- | --- | ----- |
| `<Library>` | `<https://…/llms.txt>` | Index only |
| `<Library>` | `<https://…/llms-full.txt>` | Full docs — deep reference |

<!-- skeleton:begin — oss-skeleton's; .skeleton/sync replaces this block, edit it upstream -->

## About this file

Single source of truth for the rules on this repo. `AGENTS.md` is a cross-tool
convention — [agents.md](https://agents.md) lists Codex, Cursor, Gemini CLI,
Copilot's coding agent, Devin, Zed, Aider, Amp, Jules, Windsurf, opencode, goose,
Junie and others as reading it natively. **An agent that does not read it gets
none of these rules**, and the table below says what it does get.

**Never write project instructions anywhere but here** — in § Project, never
inside the skeleton block. Not in `CLAUDE.md`, not in `.codex/AGENTS.md`, not in
`GEMINI.md` — those are one-line pointers or nothing at all. One file, no drift.

## Which agents this supports

The rules travel everywhere. **The guards do not**, and that gap is what to know
before trusting this repo with an unfamiliar tool.

| Agent | Gets |
| ----- | ---- |
| **Claude Code** | Everything. It is not on the agents.md list and reads this file only through the one-line `CLAUDE.md` — verified on 2.1.231, so keep that pointer |
| **Codex** | Rules, Git hooks, `.codex/` permissions. No hooks: it resolves those through its plugin system, so a project-level `.codex/hooks.json` is silently inert |
| **Any other agents.md reader** | Rules and Git hooks. None of the `.claude/` guards |
| **Anything else** — Grok included, it is not on that list | Git hooks, because Git enforces those itself |

**Sections marked `[Claude Code]` or `[Codex]` are tool-bound: skip them if you
are neither.** Everything else applies — the pipeline, the gate, the conventions,
TDD, the infrastructure rules.

**If the guards do not cover you, say so once at the start of a session.**
`.githooks/` still stops a commit or push to `main` and that is genuinely all:
nothing will stop you running a destructive command or handing over an
unchallenged plan. The human should know which of the two they have.

Fill in § Project when this skeleton is copied into a real project.

## Setup

Start a project with a template copy, not a clone — a copy begins with one
commit, a clone carries this skeleton's own history into every project:

```bash
gh repo create <org>/<name> --template OSS-Ventures/oss-skeleton --private --clone
```

A template copy: the steps below. An existing project, or one updating to the
skeleton's latest: § Port the skeleton into a project.

Once per clone, before anything else:

```bash
git config core.hooksPath .githooks
make doctor                       # says what is still missing; fails (make exits 2) on a ✗ line
```

This activates the protected-branch guard (`.githooks/`), which is what actually
stops a commit or push landing on `main`. It is **not** installed by cloning —
Git ignores repo hooks until `core.hooksPath` points at them, so a fresh clone is
unprotected until someone runs that line. Verify with
`bash .githooks/protected-branches.test.sh`.

The two lines above are the whole of the universal setup: they work for any
agent and for a human at a terminal. Everything below is per-tool.

### The Codex CLI `[Claude Code]` `[Codex]`

A hard dependency for the plan challenge and for `full-review`, and for nothing
else — an agent that is neither can skip this and lose those two things:

```bash
codex --version   # must be >= the floor .claude/bin/codex-run enforces (0.146.0)
codex login       # if `codex doctor` reports auth is not configured
```

`codex-run` refuses rather than guesses below that floor: the flags and event
names it pins are a 0.146.0 contract, and `docs/codex.md` lists what silently
changes shape when they are wrong. `codex doctor` is the fastest way to see auth,
sandbox and effective config in one place.

**`make doctor` is the check that a clone is actually set up**, and it exists
because every guard in this repo fails open. A missing `jq` disables the shell
guards in `.claude/hooks` silently; the secret-dump guard, unregistered in
`.claude/settings.json`, never runs at all; a `core.hooksPath` nobody set leaves
`main` unprotected while every rule in this file still says it is guarded. A guard that
fails open needs something that notices, or its failure mode is
indistinguishable from working. So is a project's own `CLAUDE.md` that neither
imports `@AGENTS.md` nor links to it: Claude Code then loads none of these rules, and
nothing else says so. `✗` lines are blocking and fail it, make exiting 2; `·`
lines are informational and leave it passing — among them a filled gate whose
`.skeleton/project.json` `base` and `gate` profiles install nothing, so CI
would run `make all` on a bare runner (§ Port the skeleton into a project). While a gate target is unfilled its last line says the gate is not set up, still passing when nothing else fails.
It also reads `.maestro.yml` once its `project` is filled in: every problem the default run reports is a `✗` (epics off, an empty `write_paths`); the gaps that are not problems, such as an empty `epic.integrator_paths` or `ui_paths`, are a `·` (`docs/maestro.md`).
A project adds its own checks with `DOCTOR_HOOK` in its Makefile: when non-empty, `doctor` runs it as its own `sh -c` program after its own checks — make reads it first, so a shell `$` is written `$$`, a `#` ends it, and it stays on one line, a longer check going in a script it names — the hook prints its own `✗` and `·` lines, and a non-zero exit fails `doctor` like any `✗`.

It asks `codex-run check` rather than `command -v codex`, so the answer is the
launcher's own version floor and cannot drift from it — a CLI that is present
and too old fails every later run, which is not "set up".

### The code index

Pipeline step 0 sends you here. CodeGraph wires itself into Claude Code, Codex
and Cursor; an agent it does not support falls back to grep, which step 0 already
names as the fallback:

```bash
codegraph install   # once per machine — wires the MCP server into Claude Code, Codex, Cursor
codegraph init      # once per clone — creates .codegraph/ and builds the graph
```

Two separate steps, and the first indexes nothing: `install` only writes agent
config, `init` builds the graph. A file watcher then keeps it current, so there
is no re-index command. `.codegraph/` is gitignored — per-clone, never committed
— and `init` is worth running once the clone has real code in it, not before.

### Install ECC — recommended, once per machine `[Claude Code]`

[ECC](https://github.com/affaan-m/ECC) is the agent harness this skeleton
assumes around it — agents, skills, commands, rule packs: `npx ecc-universal
setup`. **One install method, never two**, and only from the official
repository or npm package. It installs per machine, into `~/.claude/`, so it is
a recommendation to the human, not a step an agent can complete. It ships rule
packs into `~/.claude/rules/ecc/`: **keep one rules directory, delete the
other**, and when ECC and this file disagree, **this file wins**. This repo's
reviewer is **`oss-reviewer`** — never ECC's `code-reviewer` in its place. A
clone's first agent file needs `/reload-skills` or a new session before it can
be spawned. the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md) has why each of these is a rule.

### The project itself

§ Project names the commands.

### Port the skeleton into a project

A project that did not start from the template, or one on it that wants the
skeleton's latest, runs the sync **from a skeleton checkout**, on a clean tree:

```bash
git -C ../oss-skeleton pull               # or clone OSS-Ventures/oss-skeleton there
../oss-skeleton/.skeleton/sync .          # refuses a dirty tree, so the diff is only the sync
git diff                                  # review it, then commit it on a branch
```

Nothing is merged by hand: every file has one owner, and `.skeleton/manifest`
says which.

| Kind | On a sync | In the project |
| ---- | --------- | -------------- |
| **owned** — hooks, launchers, agents, skills, the scripts `/specify` and Maestro's publisher run and their suites, `.github/scripts/`, `close-done-issues.yml`, `skeleton.mk`, `.skeleton/`, the skeleton's docs | overwritten | never edited — a fix goes upstream |
| **rendered** — `gate.yml` | regenerated from `.skeleton/templates/` and `.skeleton/project.json` | never edited — see below |
| **merged** — `.claude/settings.json`, `.codex/rules/default.rules`, `.gitignore` | the skeleton's required entries added, or its marked block replaced; nothing of the project's removed but an entry the skeleton names in `retired.allow`, printed when it goes; a required `Read` deny the project lists in `.skeleton/settings-lift` is not added, and every sync prints it | the project's, around the skeleton's part |
| **seeded** — `Makefile`, `CLAUDE.md`, `.codex/config.toml`, `.skeleton/project.json`, `.skeleton/settings-lift`, `.skeleton/rules.project.tsv`, `.github/agent-migrations`, `.skeleton/project-spec-check`, `.maestro.yml` (`docs/agent-loop.md` § `.maestro.yml` is the one source of the path lists) | copied only when absent; a later skeleton change is listed for a hand diff — `project.json` only while it does not validate, `.skeleton/project-spec-check` never (it is entirely the project's) | the project's |
| **`AGENTS.md`** | the block between the markers is replaced | everything outside the markers |

**A project changes its workflows in one file, `.skeleton/project.json`**: edit
it, run `make skeleton-render`, and commit the file with what it renders. A hand
edit of the rendered workflow fails `make harness`. **A sync that would render
over a hand-kept `gate.yml` refuses**, writing nothing: move the file's
toolchain steps into `project.json`, diff a render against the file, then sync
again with `--adopt-rendered`.

**Importing into an existing project**, in order. A template copy skips steps
2, 5 and 6: its `Makefile` already includes `skeleton.mk` and defines
`PARALLEL`, and § Setup's two lines are steps 5 and 6. It still owes steps 3
and 4 (§ Project, `.skeleton/project.json`), the `Makefile`'s gate targets, and
step 1 once: a copy carries no `.skeleton/lock`, so until its first sync writes
one, `make harness` checks only the rendered files and an edit to a
skeleton-owned file goes unnoticed (`docs/sync.md` § The lock and `--check`).

1. Run the sync above and review its diff.
2. In the `Makefile`, delete the targets the sync says `skeleton.mk` now
   defines, and add `include skeleton.mk` and a `PARALLEL` (§ Gate).
3. Fill in § Project. A project that hand-merged these rules before moves its
   own values there and deletes the old copy; its own decision entries
   stay in the decisions doc § Project names.
4. Fill in `.skeleton/project.json`, then `make skeleton-render`.
5. `git config core.hooksPath .githooks`.
6. `make doctor`, until it prints no `✗` line.

A project line of `.gitignore` that must win over the skeleton's block — a
negation — goes below the block's end marker. `make harness` runs `.skeleton/sync
--check`, which fails on any edit the next sync would silently revert. **Read
what a sync prints**: an edit of yours to a skeleton-owned file that it put
back, with the diff of what was lost, and every field the skeleton's § Project
gained that yours lacks — the sync never writes § Project, so those are yours
to add. What the sync refuses, what it writes and says, the lock, everything
`--check` holds and the bounds of `project.json`'s schema: `docs/sync.md`.

**A release that retires files names a group**: the sync refuses until
`--retire <group>`, deletes the owned files it can prove unchanged, and lists the
seeded ones for you to delete (`docs/sync.md` § Retiring a file the skeleton used
to ship). This release's group is `agent-lane`, and `project.json` is migrated to
schema v3 in the same sync; `docs/agent-loop.md` § Upgrading a synced project is
the procedure, and ports the lane's lists into `.maestro.yml` before deleting
them.

## Docs map

Reference detail lives in `docs/`. `AGENTS.md` stays lean and points here — if a
section of this file is growing into reference material, it belongs in a doc.

| Doc | Covers |
| --- | ------ |
| `docs/codex.md` | Codex CLI behaviour, the launcher's contract, the plan gate's three legs |
| `docs/agents-eval.md` | The behavioural eval of Claude Code and Codex on the critical rules: what `make agents-eval` runs, how a run is graded, what its results mean |
| `docs/instructions.md` | Which instruction file each agent loads and when, where each kind of rule belongs, and what the rule ledger `.skeleton/rules.tsv` proves |
| `docs/guards.md` | How the three guard layers work, what the permission matcher actually matches, the named gaps |
| `docs/secret-dump-guard.md` | The hook that refuses a command printing a credential file, and the `Read` deny list beside it |
| `docs/lots.md` | The `make lot` hook contract, the lot env file, which env keys are stripped and why, a worked Postgres-per-lot example |
| `docs/maestro.md` | Onboarding a project onto Maestro, the external publisher: what is shared, and the six steps per project |
| `docs/agent-loop.md` | Maestro and `.maestro.yml`: the one source of the path lists, the write boundary `/specify` runs, append-only migration directories, epic mode's integrator files, closing issues after a merge, upgrading a project off the retired `agent:go` lane and what that gave up |
| `docs/previews.md` | Per-PR previews: how a pull request gets one, the three workflows, the database contract, the `preview` block, what the trust model holds and what it does not, the first-apply runbook |
| `docs/sync.md` | What `.skeleton/sync` writes and refuses, the lock, what `--check` holds, the `.gitignore` block, the bounds of `project.json` |
| `docs/terraform.md` | How `tf-apply` works, what it refuses, what Terraform covers on its own, and the cleartext plans it keeps and reaps |

The skeleton's own decision history — what was tried, what replaced it, why —
lives in the skeleton repository and is never synced; a project's own
decisions directory stays its own.
The project's own docs are listed in § Project docs.

**A decision that cost something to learn goes in a decisions doc**, not into
a paragraph here explaining what an earlier version got wrong — a skeleton rule's
in the oss-skeleton decision history, upstream, a project's in the decisions doc § Project
names. This file tells an
agent what to do; a reader who wants to know why a rule has its shape goes there.
That split is what keeps this file readable as it accumulates rules.

**A log every pull request appends to is one file per entry**, in a directory
whose listing is the index: one shared file conflicts on every pair of
concurrent pull requests, and GitHub's server-side merge ignores `merge=union`.

## LLM Docs

**Fetch and read the relevant URL before working with that library.** Your memory
of a library's API is unreliable and silently out of date; the `llms.txt` costs
one fetch and settles it. The project's libraries are in § Project libraries —
an empty table there means every library task starts with a guess.

| Library | URL | Notes |
| ------- | --- | ----- |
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
  and the package registry § Project names.

Prefer adopting or porting a proven approach over net-new code. Say what you
found and why you did or did not use it.

### 1. Spec

Brainstorm, then plan mode. The plan is challenged by Codex before it reaches you
(§ Plan challenge) — that is automatic, not optional. Get sign-off before writing
non-trivial code.

**A feature that will be built in lots goes through the `specify` skill**
(`/specify`, `.claude/skills/specify/`): brainstorm, the plan in lots written by
`oss-spec-planner`, the Codex challenge, then one fresh `oss-spec-auditor` pass
checking that nothing the human asked for was dropped and that every file has
one owner, then the epic and one issue per lot in the brief Maestro accepts,
labelled `epic` and `lot` — refused before the first is filed when two
lots own a common file, which Maestro would refuse too, or when a brief names a
file or an `exists:` symbol the default branch lacks (`.github/scripts/spec-audit`) — then
`oss-spec-filed-auditor` auditing the issues as filed against the human's own
words, then `make spec-check` on the epic (which also runs the project's own
`.skeleton/project-spec-check` on every lot body), repaired automatically only where the
fix preserves the plan's meaning and otherwise proposed to the human in one
batch, and a question whether to apply `maestro:go`, which it never applies
unasked. Every decision in the plan was already the human's while
brainstorming, so filing it needs no second sign-off; the label does, because it
spends model time on the body as it stands. The audit is not the challenge: the
challenge attacks the design, the audit checks the plan covers every ask, file,
seam and unhappy path.

**A medium or large feature gets a GitHub issue once its plan is settled —
signed off, or under `/specify` decided with the human while brainstorming —
and that is where its plan lives.** A fix or a small feature does not: its PR body is the whole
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
- **Tick it when it is merged**, not when it is written — step 10 is where that
  happens, and the PR that merges names which tasks it delivered (step 9). A
  checklist ticked at write time tracks intent, and intent is the one thing
  nobody needed recording.
- **Do not decompose a small feature.** A change that did not warrant an issue
  does not warrant a checklist; twelve tasks on a two-hour change is the failure
  mode this borrows *from*, not the reason to borrow it.

Reorder or add tasks as the work teaches you things. Do not delete one that
turned out unnecessary — strike it (`- [x] ~~…~~ not needed: <why>`), because the
thing you decided against is the part a reader six months out cannot reconstruct.

**Write the plan so several builders can run at once.** A plan that reads as
one sequence gets built as one sequence, whatever the tooling underneath would
have allowed. Split the work into **lots** — one builder's whole batch — and say
what makes them independent at plan time, where saying it is cheap:

- **The seams are decided in the plan, before the fan-out**: shared types,
  signatures, file paths, the config contract. Lots left to invent their own
  seams do not compose, and integration is where you find that out.
- **A lot owns its files exclusively.** No two lots running at once write the
  same file. **The shared registry files stay the integrator's** — the barrel <!-- rule:integrator-owns-registries -->
  export, the router table, the schema index, the lockfile, the migration
  list. **Migrations with no list file** — a directory read by glob or
  embedded — are the same hazard unseen: two lots each add number `0042` under
  different names, git reports no conflict, and the integrator numbers them at
  merge. Keeping all of these the integrator's is what stops "they both touch
  one file" collapsing a whole feature into a single lot: overlap on a
  registry is not architectural dependence.
- **Lots run in waves.** Everything in a wave runs at once, and the next wave
  starts when the previous one is integrated. A wave ends at its slowest lot, so
  the lot after the slowest one is free and widening past it is not. Cap the
  width at what you can brief well and integrate in one sitting; nothing has
  measured the right number.
- **Not too small — this is the rule that gets broken first.** A lot is at least
  a commit's worth of work and reviewable on its own. Three disqualifiers, and
  any one of them means it is not a lot: you cannot name a test it lands; the
  brief costs more than the work; it cannot be described without describing its
  neighbour. Fold it into a neighbour, or do it inline. **Never split to raise
  the count** — invented independence is paid for at integration, by the one
  agent that cannot parallelise, and a wave of six trivial lots is slower than
  two real ones once the briefs, the worktrees and the reviews are counted.
- **Lots are an execution plan, not a delivery plan.** They are not checklist
  items and are never ticked. The checklist above tracks what merges; lots track
  who builds what inside it.

Step 2 says how a wave actually runs.

**Neither plans nor specs are ever committed to this repo.** The plan file is
scratch, outside the tree (`~/.claude/plans/…`): a committed plan rots the moment
the code diverges from it, silently, because nothing type-checks a plan. The
issue is the durable record, and it carries the discussion and a number the PRs
point at.

The body carries the agreed plan **and the Codex objections you rejected, with
why** — the most useful thing in the issue six months later, and the first thing
a plan file loses. If the plan changes materially after sign-off, comment on the
issue rather than editing it into agreement with what you ended up doing.

**Always branch. Never commit to `main`.** Work that runs beside other work — a <!-- rule:no-commit-on-main -->
parallel lot (step 2), or any code-writing sub-agent, lot or not — gets its own
worktree, and only under `<repo-root>/worktrees/<name>` — never `/tmp`, never <!-- rule:worktrees-under-worktrees -->
`~/.worktrees`. **`make lot name=<slug> n=<1..9> [base=<ref>]` makes one**:
`worktrees/<slug>` on its own branch `lot/<slug>`, since Git refuses to check
one branch out twice. It refuses before acting on a bad name or `n`, on an
existing directory or branch, and when `.env.lot` would not be ignored. The
`Agent` tool's own `isolation:"worktree"`/`"remote"` is no substitute: it
branches from the default branch rather than your `HEAD`, and lands outside the
one location this repo ignores and cleans up, with none of the env setup below.
A dispatched sub-agent — `fork` included — inherits no isolation of its own.
**Remove a worktree once its work is merged** (step 10): nothing else collects
them, and each holds a copy of the env files.

**`make lot` copies the gitignored env files in**, since a worktree without them
silently binds default ports. **Each lot then needs its own ports and its own
database**, or the second lot to run its tests collides with the first —
intermittently. So the copy drops the keys in `LOT_ENV_STRIP` — by default the
port and the database URL, `DEFAULT_STRIP` in `.claude/bin/lot`; an appended
override would be dead under a first-wins env loader — and writes `.env.lot`
with `LOT_NAME`, `LOT_N` and `LOT_PORT_OFFSET`; **the project's env loader must
read `.env.lot`**, or the lot's values never reach the app. The project's own
isolation — a database per lot, ports from the offset — goes in `LOT_HOOK_CREATE` and
`LOT_HOOK_REMOVE`, run with `LOT_NAME`, `LOT_N`, `LOT_PORT_OFFSET` and `LOT_DIR`
exported; § Project lists the per-lot overrides, and `docs/lots.md` has the hook
contract and a worked Postgres example. **Isolation axes that must move
together** — a dev-server port and the proxy target it points at, a database and
the URL that names it — are derived from the one offset in one hook, never set
separately. **A fresh worktree has no installed dependencies**, so a pre-commit
hook that runs project tooling makes it uncommittable: install them in
`LOT_HOOK_CREATE` or by hand, never bypass the hook. Without a create hook the
stripped keys are absent, and `make lot` says so. Give each live lot its own
`n`: `make lot-list` warns when two share one. Lots that cannot be made disjoint
**do not run their tests at once** — build in parallel, test in sequence, and
say so in the brief. Run every command from inside the worktree, and **hand the
developer the absolute path** `make lot` prints: `cd /abs/path/to/worktree && …`.

### 2. Build

Implement the whole slice in one batch, not drip-fed micro-diffs. Follow § TDD
and § Conventions, plus this project's own build conventions in § Project.

**If the build starts well after the plan did, re-fetch and diff the default
branch first** — a sibling pull request can land the same fix, or move a seam
the plan relies on, in the meantime, and a plan built against a stale tree
spends a wave rediscovering it.

**One builder per lot, and a wave's lots all run at the same time.** The builder
is the most capable model available — `[Claude Code]`'s picks are in
§ Sub-agents, and an agent that is not it can skip that section. **Each lot
builds in its own worktree and on its own branch** (step 1): exclusive file
ownership does not make a shared tree safe, since formatters, generators,
snapshots, lockfiles and whole-repo test runs all cross lot lines.

**An agent that cannot run lots at once does not pay for them.** It builds them
in sequence, in one tree, and reviews the assembled diff — no worktree per lot,
no brief, no lot review.

A lot brief carries five things — the goal, the files it owns, the files it may
read, the seams it must honour, and the tests it must land — and names its
entry points as `file:function`, where the builder starts, since a brief that
lists only files sends it exploring; a lot spanning three or more layers is split
at a layer boundary unless it cannot be (`.claude/skills/specify/`). **A lot that finds a
seam wrong stops and says so**; it never changes the seam itself. The integrator
changes it and re-briefs, because a seam quietly adapted in one lot is a break in
another, discovered later and further away. A lot runs the step 3 targets that
mean something in a partial tree — its own tests — and no more: a whole-repo
typecheck in a worktree missing another lot's files fails for reasons that are
not the lot's.

**The integrator merges each lot into the feature branch; the commit that lands
the feature is still written by hand, at step 7.** The builder commits its own
lot as narrative-free git (§ Sub-agents) — a ref for the lot review to diff
against — and **those commits are squashed into the hand-written one at step
7**, so what reaches `main` is never a row of hollow messages. The gate runs on
the integrated tree (§ Gate).

**A slice that starts from a Claude artifact has a skill**:
`.claude/skills/artifact-port/` — the real component in its real place against
real data, plus a Playwright check that can block because it renders that same
component once under the artifact's own data, where identical content on both
sides makes every remaining pixel a defect. Its inventory phase stops and waits
for the human before any component is written: that is step 1's sign-off
arriving where the facts are, not a second gate, and it replaces neither the
plan challenge nor the review cycle.

### 3. Verify locally — the fast loop

Run **the individual targets you are touching** — `make test`, `make lint`,
`make types` — to fail before spending a review pass on code that does not build.

**Not `make all`** — it runs once per commit, at step 7 (§ Gate).

**Assume CI gates nothing until you have read the workflow files and confirmed
otherwise** — jobs gated on a label, on a branch, or on a path filter do not run
on your PR, and a suite that exists is not a suite that ran. § Project records
what CI gates here; state what actually gates this change.

### 4. Review and fix the source

§ Review cycle, on the source alone. **Docs come after, at step 6** — writing
them before the review means every surviving finding invalidates a paragraph,
and the next cycle then finds the stale paragraph rather than a defect. That is
the prose treadmill the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md) records, and its cause is the order of
these two steps, not the reviewer.

### 5. Freeze the source

The last surviving finding is fixed and the source is settled. Nothing below
changes behaviour; if something does, go back to step 4.

### 6. Update docs

Now, against the frozen source. Rewrite the affected section as a clean whole —
no dated changelog, no "as of today" notes. Conventions go in `AGENTS.md`,
reference and history in `docs/*` (§ Docs map). Docs land in the same commit as
the code.

Docs get **one pass and no review cycle of their own**, and `make harness` runs
`docs-check` to earn that: every `§` pointer resolves to a heading that exists,
every referenced `docs/*.md` exists, every documented self-test script exists,
and this file stays under its byte budget. A dangling pointer fails CI.

**What no script checks is whether a sentence is true**, and that is the failure
this repo suffers from most. It stays yours, under the two prose rules in
§ Conventions: a quoted figure carries the command that produced it, and a
"because X" is checked against X before it is written.

### 7. Commit

**Run `make all` first, on the tree you are about to commit** — the run of <!-- rule:gate-before-commit -->
record (§ Gate). Report what it printed.

Commit on the feature branch — **never on `main`**. Stage explicit paths, never <!-- rule:explicit-staging -->
`git add -A`. Never `--no-verify`: the hooks are the point. Conventional-commit <!-- rule:no-no-verify -->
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

**Issue and PR bodies are written in English, then French.** Both, in that <!-- rule:pr-body-bilingual-three-sections -->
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

**"None" is a valid answer, and it is written out** — an absent heading is
ambiguous between "nothing to say" and "forgot". `## Limitations` is the one to
keep honest: anything not covered, and anything claimed but not verified, belongs
there rather than in a sentence phrased to survive a skim.

**A PR that changes behaviour may add an optional `## How to test`** (`## Comment
tester`, in the French half): numbered steps a reviewer can replay, each with what
you saw when you ran it. Not required, and the three sections above stay as they
are; it is the claim a reviewer can re-run instead of taking on trust.

**A PR that has an issue links it**, in its body — and a fix or small feature
that never needed one (step 1) links nothing and says so in a line:

- `Closes #<n>` on the PR that finishes the plan.
- `Refs #<n>` on a PR that only advances it. `Closes` on a partial PR shuts the
  record while the work is half done, and the PRs that follow have nothing left
  to hang off.

**Then name the tasks it delivers**, on the line after the link — the issue's
checklist items, in the words the issue uses:

```markdown
Refs #<n> — delivers "<one checklist item, in the issue's words>" and "<the next>"
```

One line, **never a copy of the checklist**: the issue holds the list, the PR
says which of it just landed, and step 10 ticks from that line. A PR that
delivers no whole task says that instead — a sign the task was cut too coarse.

The link goes in the **PR body, never the commit message** (step 7): commits
describe a change, the PR the work, the issue the plan, so a commit can be
cherry-picked or reverted without a stale issue number.

### 10. Land

**Never merge the PR. The human does, and only when they say so.** A green gate <!-- rule:never-merge-unasked -->
and clean reviews make it *mergeable*, which is a different question from
whether it should merge now. Open it, report it, and stop. A standing "merge it
when it's green" from the human is the only thing that changes this, and it
lasts for the change it was given for, not the next one. Closing a PR is theirs
too. The lot merges of step 2 are **not** this and need no permission: the line
is `main`.

**After the human merges, a delivered plan leaves no open issue.** Three things
happen to every issue the merge touched, and only the first by itself:

- **Its state.** `Closes #<n>` closes it on merge; `Refs #<n>` closes nothing.
  Read the issue against what actually shipped, not how done the work feels —
  fully delivered → close it; work remaining → leave it open. A `Closes` that
  should have been a `Refs` shuts a live plan with no warning: reopening it is
  part of this step. On a Maestro pull request the closing lines are Maestro's
  (`docs/agent-loop.md` § Closing the issue); reopening one it got wrong is
  still yours.
- **Its checklist.** Tick the tasks the PR's body named (step 9), and only those.
- **Its comment.** Always, closed or open: one short paragraph — what landed,
  which PRs delivered it, what the plan promised that was dropped or deferred
  and why, and on an issue staying open, what is left. A state change says the
  issue ended, never what landed.

```bash
gh issue comment <n> --body-file <file>          # already closed by `Closes`, or staying open
gh issue close   <n> --comment "$(cat <file>)"   # you are the one closing it, after `Refs`
```

`gh issue close` has no `--body-file`, so the second is inline — the body is
still written to a file first.

**Then clean up, in the same sitting, whoever merged.** A merged PR leaves the
feature branch and every `lot/*` branch and worktree it spawned; a stale
worktree holds real credentials, and the next `make lot` refuses a name that
survived:

```bash
make lot-list                                  # the lots still checked out
make lot-remove name=<slug>                    # per lot: its remove hook, worktree and branch
git push origin --delete <feature-branch>
```

`make lot-remove` runs `LOT_HOOK_REMOVE` first, then removes the worktree and
the branch. It refuses a lot you are standing in, one with uncommitted changes,
one not merged into your `HEAD`, and a directory git does not register as a
worktree; discarding unmerged work is a `git branch -D` the human types.
`make lot-list` reporting no lot is the check that this step happened.

## Gate

**`make all` is the gate.** One target, in every project, that replays what CI
replays. Fill it in first — an unrun gate reported as green is the failure this
repo cares most about preventing.

**Two files, two owners.** The `Makefile` is the project's: `PARALLEL` and the
step targets below, each a placeholder until filled in. It includes
`skeleton.mk`, which is the skeleton's and holds the machinery — `all`,
`gate-ready`, `doctor`, `help`, `harness`, `harness-linux`,
`skeleton-render`, the `lot` targets of step 1 and the two repository checks
below — so a sync updates it without touching a project command.

| Step     | Command                        |
| -------- | ------------------------------ |
| Lint     | `make lint`                    |
| Types    | `make types`                   |
| Tests    | `make test`                    |
| Coverage | `make coverage`                |
| IaC      | `make iac` — `terraform fmt -check -recursive` only, and a missing terraform CLI fails it: a warning exits 0, so CI's job reports green over a check that never ran. `validate` needs `init`, which downloads providers, so it stays out of the gate (§ Infrastructure) |
| Harness  | `make harness` — the guard suites, filled in already, the doc-link check among them, all at once through `.github/scripts/run-parallel`, the Python the skeleton owns — `.py` files and python-shebang scripts, by its lock or manifest, never the project's own — under ruff's default rules when `ruff` is on `PATH` or `HARNESS_RUFF` names one — CI and the `harness-linux` image install a pinned one there — a skip line when neither; native, and the target CI's `harness` job runs |
| Harness under Linux | `make harness-linux` — `make harness` natively on a Linux host, and elsewhere in a digest-pinned `ubuntu:24.04` container: Docker required on a Mac, a refusal without it |
| Doc links | `make check-docs` — every relative markdown link resolves, case-checked; anchors are not checked |
| Action pins | `make check-actions` — every action pinned to a commit SHA with a `# <tag>` comment, the tag resolved when `gh` is logged in and said when it is not |
| Setup    | `make doctor` — not part of the gate; see § Setup |
| Help     | `make help` — not part of the gate: lists every target with a `## target: description` comment, in `skeleton.mk` and the `Makefile` |
| Agents eval | `make agents-eval` — not part of the gate: behavioural eval of Claude Code and Codex on the critical rules; real model calls, so run by hand (`docs/agents-eval.md`) |
| Workflows | `make skeleton-render` — not part of the gate: regenerates `gate.yml` from `.skeleton/project.json` (§ Port the skeleton into a project); `make harness` fails while it differs from what it renders |
| **All**  | **`make all`** — the targets `PARALLEL` lists, in parallel: Lint, Types, Coverage, IaC and Harness under Linux as shipped |

`Tests` is absent from `make all` on purpose: `Coverage` runs the same suite with
the threshold attached, so listing both would run it twice. The individual rows
are for the tight loop while writing; `make all` is what authorises a commit.

**`make all` runs the guard suites under Linux; `make harness` stays native.**
A suite can pass on a Mac and fail on CI's Ubuntu runner, so on a Mac
`harness-linux` needs Docker, and without it refuses, naming `make harness` — it
never falls back to the native run, which would report green over the check that
did not run (the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md)).

**A silent harness is not a hung one.** One `make harness-linux` on
2026-10-15 (Apple-silicon Mac, Docker) printed 92s for its slowest suite,
`bash .skeleton/sync.test.sh`.
While the suites run, `run-parallel` prints a progress line to stderr every
`RUN_PARALLEL_PROGRESS` seconds (default 60, `0` for none). An interrupted
`make harness` keeps its logs and prints their directory, except off Linux,
where `harness-linux`'s container takes them with it.

**`make all` runs once per commit, at step 7, on the tree being committed** —
not at step 3, not after each review fix. That is the run of record: a gate that
passed before docs, review fixes or a rebase verified a tree that no longer
exists, and a gate run three times per commit is a gate people start skipping. A
second commit gets a second run. Report what the gate printed, including the
coverage number; never assume it passed, never report a fix whose gate you did
not run.

**Building in lots is the one exception**: nothing on a lot branch is gated, nor
is the integrator's merge of each wave into the feature branch. The run of
record stays the one on the integrated tree at step 7.

**`PARALLEL` is the project's whole say over `make all`**, which runs the
targets it lists at once. It lists plain target names, at least one, and never
`all`: every target that reads it refuses anything else, naming the fix, and
`make doctor` reports an unusable one as a `✗` — every target but `gate-ready`,
which answers only whether a gate target, or one it reaches, is still a
placeholder, read off make's own rule database (`make -pq`, which runs no
recipe). CI reads a `gate-ready` refusal as "unfilled, skip", so a broken
`PARALLEL` is left to `make all`, and CI goes red on it, never green. Put what the gate needs in
`PARALLEL`, never in an extension of `all` itself — `gate-ready` reads
`PARALLEL`, so an extension runs unchecked for placeholders. Move a
target out of `PARALLEL` the moment it contends for a real resource — a fixed
port, a test database, a shared build directory, a lockfile: an intermittent
gate is worse than a slow one. A parallel failure reports every broken target
rather than stopping at the first; `brew install make && gmake all` gives
readable parallel output on a Mac.

**A fresh clone's `make all` is red on purpose**: every placeholder target fails
until it is filled in. `harness` and `harness-linux` need no filling in, so they
are green from the first copy — the second wherever Docker runs or the host is
Linux. **On this skeleton itself, `make harness` green authorises a commit**;
`make all` is still run at step 7 and reported red on the unfilled placeholders,
as designed.

**CI calls `make all` too** — the same target, never a re-listing of its steps.
`.github/workflows/gate.yml` runs `make harness`, `make all`, and an `action
pins` job that fails on a tag comment that does not resolve to its SHA. The
`make all` job **skips itself while `make gate-ready` says the gate is
unfilled**, and says so in the job summary — a permanently red check is one
people learn to scroll past, the same failure as an unrun gate reported green —
so a project that fills its targets in starts being gated with no edit to the
workflow. Its toolchain is rendered
from `.skeleton/project.json`'s `base` and `gate` profiles.

**A slow gate splits into shards, declared in `.skeleton/project.json`**
(`shards`, schema v3; `docs/sync.md` § Runners and shards). Each shard is a
named list of `PARALLEL`'s targets, and `gate.yml` runs one matrix leg per
shard with `make gate-shard`. The shards must be an exact partition of
`PARALLEL`'s literal words — a target in none stops running, one in two runs
twice — which `make harness` checks (`.github/scripts/gate-partition`). The
required check stays one: the `make all` job becomes the aggregator over the
legs and passes only when every leg did, so branch protection names the same
three jobs with or without shards. A leg's targets reach `make gate-shard`
**through the environment only** (`SKELETON_GATE_TARGETS`), never as a
command-line value, which it refuses.

**`make all` does not live in a Git hook.** The hooks stay fast and mechanical;
the gate is a discipline the pipeline states. If that discipline fails in
practice, the fix is a CI job that blocks the merge, not a slower commit
(the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md) has the reasoning behind this section's rules).

## TDD — 80% coverage, enforced

Non-negotiable, and enforced by the runner's own threshold rather than by
inspection, so a drop fails the gate instead of being noticed later.

1. **RED** — write the failing test first, run it, watch it fail.
2. **GREEN** — the smallest implementation that passes.
3. **REFACTOR** — clean up with the test still green.

Rules:

- Any behavioral change ships with a test that fails before the fix and passes
  after. A fix with no failing test first is a guess.
- Code with no tests gets a characterization test before it is changed: one
  that pins what the code does today, right or wrong, and passes. Without it,
  nothing tells you what your change broke beyond the case you meant to change.
- Coverage floor is **80%** (lines and branches), configured in the test runner
  so CI enforces it — § Project names where.
- Never weaken a test, delete an assertion, or soften a guard to make the gate
  pass. That is the fix inverted.
- Tests are hermetic: no real network, no real model calls, no shared mutable
  state between tests. A test that *can* reach a live service is non-hermetic
  even if today's fixture happens to keep it unreachable. A local or per-lot
  test database the suite owns is not a live service.
- **A skipped integration suite never reads as green.** The test command, when
  integration tests need a database refuses an empty database URL, rather than
  skipping the tests and reporting a passing gate over code that never ran.
- **An end-to-end suite, if the project has one, runs outside `make all`, asserts
  against data it seeds itself (no literal dates), and must be green on the
  default branch.** An external orchestrator's QA step, or any reviewer, runs it
  against every change, and a suite already red there fails every change for
  nothing. Run it in CI or nightly from the start, or keep a named quarantine
  list that § Project's E2E suite points to.
- **Integration tests seed their own rows and never borrow existing ones.** A
  test that depends on whatever the database already holds passes on one
  machine and fails on the next.
- Coverage is a floor, not a target. 80% of meaningless assertions is 0%.
- **Code and tests behave identically on arm64 and amd64.** Every runner in
  `gate.yml` is `ubuntu-latest`, amd64; an Apple-silicon Mac runs
  arm64, and so does `make harness-linux` there, since its container is
  native. A test green on one has not run on the other. Floating point is
  where they part: a compiler may fuse `x*y + z` into one FMA instruction on
  one architecture and not the other, and the last bits differ. Where exact
  bits matter — a digest, a golden file, generated data, a float equality —
  force the rounding (in Go, `float64(x*y) + z`: the spec forbids fusing
  across an explicit conversion; other languages have their own equivalent).
  Before reporting a test that pins numbers as passing, run it on the other
  architecture too: `GOARCH=amd64 go test …` under Rosetta, or the suite in a
  `docker run --platform linux/amd64` container.
- Structure a test Arrange-Act-Assert, and name it for the behavior it pins
  (`returns empty array when no rows match`), never for the function under test
  (`test getRows`) — the name is what a failure report shows first.

## Conventions

- Immutability by default: return new values, do not mutate inputs.
- Files stay focused (~400 lines, 800 hard max); organize by feature, not by type.
  **A feature never reaches into another's internals** — it uses what that
  feature exports — and **an entry point (a route, a command handler, a shared UI
  component) holds
  no business logic**: it calls into the feature that owns it.
- Functions stay small — roughly 50 lines is the signal to split, not a hard cap
  the way file size is. Nesting past four levels gets restructured with early
  returns or a guard clause rather than another `if`.
- A repeated or non-obvious literal gets a named constant; a well-known one
  (an HTTP status, `0`/`-1` as an index, a single-use local whose name already
  says what it is) does not — `oss-reviewer`'s own "skip these" list refuses to
  flag those, so a rule demanding them here would fight the reviewer that
  enforces it.
- Errors handled explicitly at every level — never silently swallowed.
- Validate at system boundaries (user input, API responses, file content).
- No secrets in source. Config through one typed module, never scattered <!-- rule:no-secrets-in-source -->
  `process.env` / `os.environ` reads.
- **All outbound HTTP goes through one boundary client per outbound service**,
  the sibling of that config module: base URL, auth, timeout, retry and error
  mapping live in it, never in a call site's own `fetch` / `requests` call. A
  vendor's own SDK can be that client.
- **A comment says a non-obvious why, or points to the rule's owner, and never
  refers to the conversation that produced it** ("as discussed", "per the
  review", "the new approach"). What the
  code does is the code's to say; a comment that needs the session to make sense
  is noise once the session is gone.
- **Generated code is never hand-edited**: change its source and regenerate. A
  hand edit is reverted by the next generation, silently.
- **Dead code is deleted, not commented out.** Git holds the old version.
- **One derivation owns a rule, and its named mirrors move with it.** A
  predicate, a mapping or a comparison that more than one place needs is
  written once and called; where a mirror cannot be a call (another language,
  a doc, a schema), name it next to the owner so a change finds it. Never
  re-spell the comparison inline.
- **A surface that opens another hands over what it resolved** — the id, the
  row, the decision — and never makes the target re-derive it from a label or a
  query that can resolve differently the second time.
- **Rows are found by a stable handle, never by the label shown to a user.**
  Labels are edited, translated and duplicated; a lookup that matches more than
  one row is a refusal, not a pick of the first.
- Naming: `camelCase` for variables and functions, `PascalCase` for types,
  interfaces and components, `UPPER_SNAKE_CASE` for constants, a boolean
  prefixed `is`/`has`/`should`/`can`, a custom hook prefixed `use`. The
  `<placeholder>` convention in this file is the one deliberate exception.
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
- **A count of this repo's own files, checks or cases does not go in prose.** It
  is the one figure class that rots with nobody touching the sentence: the file
  changes, the number does not, and the command quoted beside it is what a reader
  uses to disprove you. Provenance is not enough here — name the command and let
  it answer. A doc claiming "306 cases" while the suite prints 318 is worse than
  a doc that never counted, because the first one spends the reader's trust.
  **A comparison rots the most quietly** — "under two thirds", "about half" —
  since re-running the quoted command does not re-check the adjective. Keep the
  figure only where the number *is* the finding, such as a review's counts or a
  version floor, and write it in the past tense tied to the run that produced it,
  where it stays true.
- **A refactor changes no behaviour, and lands in its own commit; a commit is
  one logical change.** A structural change mixed into a behavioural one hides
  the behaviour change from the reviewer. Refactor what blocks the task at
  hand, not everything you see, and stop once the task is easy to do.
- Conventional commit types: `feat:`, `fix:`, `refactor:`, `docs:`, `test:`,
  `chore:`, `perf:`, `ci:`. Git rules live in pipeline step 7.

## Security

Checked at review time by `oss-reviewer`'s context-loading table
(§ Review cycle) — auth/tokens/crypto, an HTTP route's middleware chain, a
database query — and by its Security checklist, not by a second,
separately-run checklist that nobody actually re-reads before committing. The
substance of both, so a human skimming a diff has it without opening the agent
file:

- No secret, key, or credential in source, a fixture, or a log line — through
  the one typed config module (above), never inline.
- Every query against a datastore is parameterized; never built by
  concatenating untrusted input into a query string.
- Output rendered as HTML is escaped, or comes from a templating layer that
  escapes by default; untrusted input never reaches `innerHTML` or its
  equivalent unsanitized.
- An HTTP route carries the authorization check and the rate limiting it
  needs — read off the diff and its middleware chain, never assumed from a
  sibling route that happens to have one.
- An error surfaced to a caller never repeats a secret, a stack trace, or an
  internal path; log the detail server-side and return a generic message.
- **Where the project ships a client bundle, it is public.** No secret, key or
  tenant's data is compiled into it: assume every chunk is fetchable by anyone
  who can load the app, so what is in the bundle is published, whatever the
  route guards say.
- **One authorisation predicate, never re-spelled inline.** The check lives in
  one function every entry point calls (§ Conventions, one derivation owns a
  rule); a copy at a call site drifts from it unnoticed.
- **Role comes from the verified token, never a request parameter** the caller
  can set; in a multi-tenant project, so does the tenant. A missing grant,
  claim or role fails closed — denied, not defaulted.

**Found one anyway?** Stop before shipping anything else. Fix it, rotate
whatever secret was exposed, and check the rest of the diff — and adjacent
code with the same shape — for the same defect: one instance of a pattern is
rarely the only one.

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

**A deploy workflow queues; it never cancels a deploy in flight.** Give it
`concurrency: { group: deploy-<env>, cancel-in-progress: false }`: one deploy
runs, the newest waits, and GitHub drops the pending runs in between. With
`cancel-in-progress: true`, a project merging faster than a deploy takes
cancels every deploy before it finishes, and nothing reaches the environment.
This skeleton ships no deploy workflow, so the rule is the project's to apply.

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
| `fmt` | Free and offline — `terraform fmt -check -recursive`, the one Terraform check in the gate, as `make iac` |
| `init` | The allowlist grants only the exact `terraform init -backend=false`, and Codex no `init` at all; a bare `init`, which reaches the backend, and every other flag prompt. `-migrate-state`, `-reconfigure` and `-force-copy` re-point or copy state — confirm the exact target with the human first, like `state rm/mv/push`. Terraform's own error text on a changed backend tells you to run two of them |
| `validate` | Free of consequence, not of cost: needs `terraform init -backend=false`, which downloads providers but needs no backend |
| `plan` | Needs `init` with the backend, so it reaches the backend and its credentials. Run it before proposing any change |
| `apply` | **Only through `.claude/bin/tf-apply`** — you plan, the human confirms the digest, you run it. § Applying |
| `destroy`, `state rm/mv/push` | Confirm the exact target with the human first, then run |

Only `fmt` belongs in the gate: a gate that needs the network fails for reasons
unrelated to the change, which is how § Gate says a gate becomes one people
skip. State files are never committed and never hand-edited — the `state`
subcommands exist for that. Secrets live in the secret manager and are read by
id, never in a variable file (`docs/terraform.md` § Variable files).

### Applying

**Apply through `.claude/bin/tf-apply`, never `terraform apply` directly** — <!-- rule:tf-apply-only -->
and **from the Terraform working directory**, which is the one the plan store is
keyed on. With the config in `terraform/`, the launcher is one level up:

```bash
cd terraform
../.claude/bin/tf-apply plan            # prints the diff, and a sha256 of the plan
../.claude/bin/tf-apply run sha256:<…>  # applies exactly that plan, once
```

**Before asking for the confirmation, report what is added, changed, destroyed
or replaced, naming every destroy and every replace individually** — a count
("2 to destroy") is not what the human is agreeing to.

**The digest is the whole mechanism**: the human confirms the `run` command
carrying the digest of the plan whose diff they read, and `run` applies exactly
that plan, once. `tf-apply` refuses `TF_CLI_ARGS*` and any argument after the
digest; `plan` refuses `-out`, the state-redirecting flags and
`-detailed-exitcode`.

**It guards the mistake, never an adversary.** It is **not** an adversarial
boundary: anyone who is the invoking user can run `terraform apply` directly,
and no hook blocks that — `tf-apply` is the path worth taking, not a wall. It
cannot establish that the human read the diff, and a destroy *plan* needs no
dialog: the confirmation of § Commands bites on `run`, which always prompts.
**A direct infrastructure write always prompts, whatever a project allows**:
`apply`, `destroy`, `import`, `state rm|mv|push`, `tf-apply run` and the raw
cloud CLIs are ask and prompt rules, and `make harness` checks they are there
(`docs/guards.md` § Infrastructure writes prompt, with what they do not
cover). **The real boundary is whoever holds the production credentials and
the right to apply** — a human, or a CI job with its own approval — never the
agent's permission rules.
What it refuses and why, what Terraform itself covers — measured: the
workspace, a second apply, a cold plan, the directory — and how it keeps and
reaps cleartext plans: `docs/terraform.md`.

### Drift and exceptions

A plan showing changes nobody made is **drift**. Report it with the diff; do not
quietly apply it away — the reason it drifted usually matters more than the
drift.

Anything deliberately left unmanaged is named in the infrastructure doc § Project points to, with the reason it
is an exception. The skeleton ships one: per-PR previews (`docs/previews.md`) are created by
CI, with Terraform owning only their shells. An
unmanaged resource nobody wrote down is indistinguishable from one somebody
forgot.

## Sub-agents `[Claude Code]`

Who runs which phase of the pipeline. Say which you picked when it is not obvious
from the task. An agent with no sub-agent mechanism does every phase itself; the
rest of this section still tells it which parts of the work are worth separating.

**The rule is about capability tiers, not about model names.** Fan-out goes to
the cheapest model that can do it; the work and the judgement go to the most
capable one available; the review goes to the tier the diff earns (§ Reviewer
tiers). Names date fast — these are the current instantiation, not the rule:

| Phase | Tier | This project's pick |
| ----- | ---- | ------------------- |
| Research & fan-out (step 0) | cheapest that can search and summarise | **Sonnet**, `medium` effort — `Agent` tool `model: "sonnet"` |
| Spec & plan (step 1) | most capable | `.claude/agents/oss-spec-planner.md` — Opus, requested effort `max`; the skill passes neither a model nor an effort, so the file is the one place they live |
| Build (step 2) | most capable, and **delegated** | an **Opus** sub-agent **per lot**, in parallel, not done inline |
| Code review (step 4) | matched to the diff, **and not the agent that built it** | `oss-reviewer` alone by default; both it and the Codex reviewer, cross-challenged, under `full-review` (§ full-review says when). The Claude side is Opus by default, Sonnet where § Reviewer tiers says so, driven by the main agent |

Fan-out is cheap by cost policy, not by a measured claim about what a dearer
model would return.

**Build is delegated.** An Opus sub-agent implements the slice; the main agent
holds the plan, the seams, the diff and the decisions. One sub-agent **per lot**
(step 1), and **a wave is spawned in a single message** — sub-agents launched one
call at a time run one at a time. Skip the delegation for a one-line or purely
mechanical edit, where the handoff costs more than the work.

**Any code-writing sub-agent works in its own worktree**, lot or not, from an
explicit base (step 1), and is merged back exactly as a lot is (step 2): a
narrative-free commit on its own branch, folded by you into the branch you are
working on.

**The review runs in a sub-agent; the judgement around it does not.** Step 4
spawns `oss-reviewer`, so of course that part is delegated — what stays with the
main agent is everything the sub-agent must not decide:

- **which depth** — ordinary cycle or `full-review`;
- **which tier** the Claude reviewer runs at (§ Reviewer tiers) — a reviewer
  picking its own model is picking how hard its own work gets looked at;
- **which findings survive** — every one is a claim to verify against the real
  code, and a reviewer is a bad judge of its own claim;
- **whether another cycle is owed** (§ Review cycle).

The agent that *built* the slice is never the agent that reviews it, and no
sub-agent decides how hard its own work gets looked at — the self-classification
§ Review cycle refuses when it reads the re-review decision off the diff rather
than off the fixer's account. The depth itself is § full-review's to say.

### What is not worth delegating

**Delegate work whose output is the work. Do not delegate work whose output is a
claim about work.**

That line settles the two cases people reach for next, and the answer is no to
both:

- **Git — commits, pushes, PRs.** The mechanics are three commands; the work is
  the *message*, and the message needs why-this-change, what-was-rejected, and
  what the gate printed. Handing that context to a sub-agent costs more than
  writing the message with it. Worse, an agent that commits is an agent that no
  longer knows what it landed. The Claude hook refuses the `--no-verify` spellings
  and the Git hooks refuse a commit or push on `main` (§ Hooks); no guard
  catches bulk staging, which only step 7's "explicit paths" holds, and nothing
  catches a hollow message. **A lot commit is outside this**
  (step 2) — a ref with no narrative in it, like the bulk git below, and the
  commit that lands is still written here.
- **Tests.** *Writing* them is the build — RED before GREEN — so they are already
  inside step 2 and cannot leave it. *Running* the gate is one command, and
  *debugging* a failure is reasoning-bound. What a sub-agent adds in between is a
  paraphrase of the gate output, and a paraphrase is exactly how "the gate
  passed" gets reported by someone who did not watch it pass — the failure
  § Gate names first.

The exception, and it is a real one: **bulk mechanical git with no narrative** —
"which of these thirty PRs are green", "rebase these twelve branches". There is
no claim in that, so it is ordinary fan-out and belongs on Sonnet like the rest
of step 0.

## Review cycle

The ordinary cycle, for a change that was not built in lots. Driven directly,
not through a slash command: implement → spawn the
**oss-reviewer** sub-agent on the complete diff → challenge its findings against
the real code → fix what survives → repeat while a finished cycle still finds
something → freeze → docs → gate on the way to the commit (step 7, once —
§ Gate).

**Docs are not in that loop.** They come after the source freezes, at pipeline <!-- rule:docs-after-freeze -->
step 6, because writing them earlier means every surviving finding invalidates a
paragraph and the next cycle finds the stale paragraph instead of a defect.

**Two budgets, and they do not share.** Read this table before reaching for
either:

| What is being reviewed | Who runs it | Budget |
| ---------------------- | ----------- | ------ |
| One lot, on its own branch, before it merges | the integrator, running `full-review` scoped to the lot | **one review, once** — both reviewers, cross-challenged, the Claude side at the lot's tier. Not a cycle. Its fixes buy no second pass |
| The assembled diff, after every lot has merged | the integrator | **`full-review` on Opus, always** — no door to come through — then **at most two more cycles**, each owed only by the re-review rule below |

Neither budget is spent from the other: five lots cost five lot reviews *plus*
the assembled loop, and a lot review is never a reason to shorten that loop.

**Both reviewers once beats one reviewer three times**: the cross-challenge is
what tells a hallucinated finding from a real defect, and a lot's single pass is
the only reading that code gets before the next wave builds on it
(the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md)).

**The integrator fixes what a review finds; the builder is not re-briefed to.**
A builder fixing its own findings is the self-classification the re-review rule
below refuses, one step earlier: it decides what its own work needed.

**The two cycles after the assembled review are conditional, not budgeted.** The
re-review rule below decides whether either is owed, and a tests-and-docs-only
fix spends neither — so the common shape is one review, not three. Three finished
reviews of the assembled diff stays the ceiling.

**A lot's review** runs when its builder finishes and before the lot merges.
Give `oss-reviewer` the worktree's **absolute path** and the lot's **base
commit**: a linked worktree shares the repo's refs, so `main...HEAD` inside one
spans every wave merged before this lot, and a sub-agent inherits no working
directory, so every path it resolves — file reads as much as git commands —
lands in the main repo until the path anchors it. A run that died, was
rate-limited or fell back to another model is a **retry**, not the review, and
a lot whose review never finishes does not merge. **The integrator owns the
findings, not the builder**: it challenges them and fixes what survives, in the
lot's worktree, before the merge.

**The three-cycle cap lives on the assembled diff**, not per lot, and **a lot
review is never a substitute for it**: a defect in how two lots compose only
exists once they are composed, and an integrator's edit inside a lot's files is
reviewed there and nowhere else.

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

**A fix lands two inputs, not one.** The reviewer's reproducing input as a test <!-- rule:fix-lands-two-inputs -->
case that fails before the fix, **and one input that must remain allowed** — in
the same commit. The allow case is the half that matters: two more blocking
inputs never catch a fix that started refusing legitimate work, which is how a
guard ends up firing on its own documentation. If you cannot name the input that
must keep working, you do not yet know what the fix changed.

**Three cycles maximum, and only a finished review counts as a cycle.** A run <!-- rule:review-cap -->
that died, hit a rate limit, or fell back to a different model is a **retry**,
not a cycle — a degraded reviewer returning nothing is indistinguishable from
convergence, and treating it as a cycle spends the cap on a review that never
happened. Say which model actually ran.

**A third cycle whose findings all sit in the first cycle's own scaffolding is
the sign the change was over-built.** Say so in the PR and cut the scaffolding
rather than patch it a third time.

Stop earlier the moment a finished cycle produces no surviving finding. Say
which branch you took and why — "fixes were tests only, no re-review" is a
reportable decision, not a silent skip.

**Hitting the cap is never silent.** It writes a named residual into the PR's
`## Limitations`: which findings are unresolved, and what completeness was not
established. The cap is a budget, not evidence of correctness, and a change that
hits it with an unresolved finding on a security boundary does not land — it
goes to a human or to a redesign. the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md) carries the run where a
cap-out shipped silently and the residual was found the next day by an unrelated
review.

The stop is deliberate, and its price — a false sentence in a comment or a doc
ships — is paid upstream, by the two prose rules in § Conventions, not by extra
cycles (the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md)).

Every finding is a claim to verify, not an instruction to execute. Read the cited
code before accepting anything. Never accept a finding whose fix is to weaken a
test, delete an assertion, or soften a guard — that is the fix inverted.

### Reviewer tiers

**The Claude reviewer's model is read off the diff, not fixed.** `oss-reviewer`
pins `opus` in its frontmatter, so the tier is chosen by passing `model:
"sonnet"` on the `Agent` call and by nothing else. The override is **downward
only**, which is the direction that fails safe: forget it and you get the more
careful reviewer, not the cheaper one. Codex's own model is its config's business
and is not varied here.

| The diff is | Tier |
| ----------- | ---- |
| On any `any` row of the threshold table in § full-review: `.github/`, `terraform/`, `.githooks/`, `.claude/hooks/`, a migration directory, a new public interface, whatever this project cannot get wrong | **Opus** |
| Carrying an invariant no single test states — concurrency, a parser, a permission check, a state machine, money | **Opus** |
| The assembled diff of a lot-built feature | **Opus**, always — a composition defect is the one no lot review could have seen |
| Presentation front-end: components, layout, styling, copy, a story or a snapshot | **Sonnet** |
| Mechanical: config, fixtures, a rename, a generated file, a scripted refactor | **Sonnet** |
| Anything you had to deliberate over to place | **Opus** |

**Front-end is a default, not a tier.** The rows are read against what the code
*does*, never the directory it sits in: a component that interpolates untrusted
HTML, decides what a user may see, or holds a token is on the second row and gets
Opus whatever else is in that folder. The Sonnet rows exist because a layout
defect is cheap to find late and an authorisation defect is not — not because
front-end code is simple.

**Name the tier in the report.** A review whose model is not stated cannot be
weighed, and the cheap tier is precisely the one a reader wants told about. It is
also what makes the retry rule above checkable: "say which model actually ran"
needs a declared model to differ from.

## Codex `[Claude Code]` `[Codex]`

If you are neither, skip this section — nothing in it applies, and the pipeline
works without it. What you lose is the plan challenge (step 1) and the second
opinion in `full-review`; say so rather than reporting a plan as challenged.

Codex reads this same `AGENTS.md`. It needs no plugin: the `codex` CLI is a hard
dependency (§ Setup) and **`.claude/bin/codex-run` is the only way this repo
calls it** — never `codex exec` directly, whose flags have six ways of silently
doing something other than what they look like. `docs/codex.md` is the
reference: config layering, the trap table, the launcher's contract, the plan
gate's three legs, and the permission split.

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

`.codex/rules/default.rules` mirrors the allowlist and the ask rules in `.claude/settings.json`:
the skeleton's rules between `# skeleton:begin` and `# skeleton:end`, which the
sync replaces, and the project's own below the end marker. **Keep the project's
half in step with its own `permissions.allow`** — a permission granted on one
side and not the other is a mystery stall for whichever agent lacks it. `.codex/` carries **no hooks**: a project-level
`.codex/hooks.json` is silently inert.

### Plan challenge — automatic, every plan

**A plan does not reach the human until Codex has argued against it.** Before <!-- rule:plan-challenge -->
`ExitPlanMode` (the Claude Code tool the gate hooks; on another agent, before you
hand the plan over):

```bash
.claude/bin/codex-run challenge "<challenge prompt + full plan text>"
```

**`challenge`, not `ask`.** The same invocation, and the gate accepts nothing
else: `ask` is also how § Codex refutes review findings and asks for a second
opinion, so a gate that took it would count any free-form Codex turn as a plan
challenge (`docs/codex.md` § The plan gate).

Ask it to attack, not to approve: wrong assumptions, constraints missed, a
simpler approach that makes most of the plan unnecessary, what breaks first in
production, what the plan silently decided without saying so.

Objections are **claims, not instructions** — verify each against the real code.
Fold in what survives; list what you rejected and why in the plan itself, so the
human sees the disagreement rather than a plan that quietly absorbed it.

`.claude/hooks/plan-challenge-gate.sh` holds the door: it denies until the
marker names a Codex thread this repo can show actually ran here (`echo
<thread-id> > "$MARKER"`), then consumes it, so the gate denies once per plan and
cannot loop. Three legs — what the run *was*, a `codex-run` receipt, and the
rollout Codex itself wrote — and every fail-open condition is in `docs/codex.md`.

**What it proves, and what it does not.** It proves a challenge run finished in
this checkout inside the window. It does **not** prove *which plan* was
challenged, and a plan hash cannot close that here: this section requires folding
the surviving objections into the plan, so the plan reaching `ExitPlanMode` is by
design **not** the plan that was challenged — strict matching would deny exactly
those plans whose challenge did something. Read the gate for what it is: **a stop
for a rushed agent, never for a determined one.**

A trivial or purely mechanical plan still gets a challenge: say in the plan that
it was trivial and keep the challenge short. The gate asks for evidence that one
happened, not for a long one.

### full-review

The **`full-review` skill** (`.claude/skills/full-review/`) runs `oss-reviewer`
and the Codex built-in reviewer concurrently on the same diff, then hands
**each side's findings to the other model to be refuted**. The Claude side's
model comes from § Reviewer tiers — Opus unless the diff earns Sonnet, and Opus
always on an assembled diff. You referee what
survives: every finding verified against the real code, rejections quoted, drops
reported, and the surviving fixes committed and pushed to the PR. The skill is
the procedure; this section is the authority on *when* it runs.

**One pass by default** — the cross-challenge is what a second cycle used to buy.
A second cycle runs only if the fixes touched production code.

**Anything built in lots needs no door**: § Review cycle makes `full-review`
standing there. The doors below are for a change that was **not** built in lots,
where the ordinary single-reviewer cycle is still the default.

For that change it costs two reviews plus a challenge pass, so it is not the
default. **Three doors:** <!-- rule:full-review-doors -->

- **The user asked** — `/full-review`, or "double review this", "have Codex and
  Opus both look at it" in their own words.
- **The diff is on a run row of the threshold below** — a standing
  authorisation, written here, so no per-change permission is needed. A size
  row only **offers** one (below).
- **Your judgement** — a key feature, a critical debug, a change whose failure
  would be expensive to discover later. No authorisation needed for this either.
  **Say which door you came through, and for this one say why, in one line.** A
  discretion that has to name its ground stays auditable; a silent one is a blank
  cheque, and the cost lands on the human either way.

Read the threshold off `git diff --stat main...HEAD` rather than off how much
work the change felt like — a number you can check beats a feeling you cannot.
Any one run row is enough to run it, any one size row to offer it; tune per
project:

| Trigger | Default |
| ------- | ------- |
| Production source files changed | ≥ 5 (offer) |
| Lines changed in production source | ≥ 200 (offer) |
| A new module, subsystem, or public interface | any (**run**) |
| A change under `.github/`, `terraform/`, `.githooks/`, `.claude/hooks/`, or a migration directory `.github/agent-migrations` lists | any (**run**) |
| The paths § Project lists under "Cannot get wrong" | any (**run**) |

A **run** row opens the door: run `full-review` and say which row opened it. An
**offer** row is size alone, where an automatic dual review cost more wall-clock
than it found (the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md)): say in one sentence that a full review is
available, then carry on with the ordinary cycle without waiting for an answer.

Tests, fixtures and docs do not count toward the counts: a large test file is not
a large risk, and counting it would make the threshold trip on exactly the diffs
§ Review cycle says to stop reviewing.

**Which tier the Claude side runs at is a separate question from whether this
skill runs at all** — § Reviewer tiers answers the first, the doors the second. A
`full-review` at Sonnet is still a full review: two reviewers and a
cross-challenge, which is the whole of what a door buys.

Below every **run** row, the ordinary review cycle is the default — but door
three is open, and a small diff in the wrong place is exactly what it is for, as
long as the report names it: "full review, door three — this is the auth path".

## Hooks

Three layers, deliberately. **The lower a guard sits, the more clients it covers**
— which is why the protected-branch guard lives in Git and not in an agent hook, and why
an agent that is neither Claude Code nor Codex still cannot commit to `main`.

**Git — `.githooks/`** (needs `core.hooksPath`, see § Setup). Protected-branch
guard on `pre-commit`, `pre-merge-commit` and `pre-push`. Git enforces it, so it
covers Claude Code, Codex, a plain terminal and an IDE alike. `pre-merge-commit`
is not redundant: Git runs it *instead of* `pre-commit` for a merge and never
falls back, so without it a merge commit onto `main` walks straight through.
A project's own commit-time checks go in `.githooks/pre-commit.local`:
project-owned, never shipped or touched by a sync, run after the branch guard by
`pre-commit` and by `pre-merge-commit` (via `.githooks/run-local`), so for commits
and merge commits alike; a non-executable or dangling-symlink one refuses. Fast
checks only.
Self-test: `bash .githooks/protected-branches.test.sh`.

Its server-side counterpart, which holds whatever the client, is `docs/guards.md`
§ Branch protection.

Known gaps, accepted: cherry-pick, rebase, fast-forward merge, and `--no-verify`
are not caught. A `reference-transaction` hook would catch them, and would also
block a plain `git pull` on `main`. Add it only if those paths become a real
problem.

**Claude Code — `.claude/hooks/`**: `dangerous-actions-blocker.sh` on
PreToolUse `Bash|Edit|Write`, `block-secret-dump.py` on PreToolUse `Bash`, and
`plan-challenge-gate.sh` on PreToolUse `ExitPlanMode`. Registered in
`.claude/settings.json`, beside the `permissions.deny` rules that close `Read`
on the same credential paths. `docs/guards.md` has what each blocks, what fails
open, and the named gaps the suite asserts; `docs/secret-dump-guard.md` has the
secret-dump guard's.

**Three hooks, and that is the ceiling. Add one only if it blocks something or
decides something** — a hook runs a subprocess on every matching tool call, so
one that only prints is a tax on every call. Formatting belongs in `make lint`
or `.githooks/pre-commit.local`, where the pinned tool runs. The Bash checks read the
**command word and its operands**, never the raw text, so a pattern quoted in a
message or a heredoc is not a match and `rm -rf /tmp/x` is not `rm -rf /`
(`docs/guards.md` § Why the hooks are few and tokenised).

**The guard's completeness target is what the allowlist auto-approves, and
nothing more** — a list you can finish, because you wrote the allowlist. Read
each rule by how it ends — a `:*` or ` *` rule is a prefix at a word boundary, a
rule with no wildcard an exact match, and none of them substrings — and remember
the matcher strips wrappers before matching; `docs/guards.md` has both, with the
measurement. Anything outside the target prompts a human, which is where an
irreducibly dangerous command belongs. **Say so rather than growing the
guard**: a guard that claims a surface it does not cover is worse than one with
a stated bound.

**Widen the write boundary with `ALLOWED_PATHS` in `.claude/settings.json`**,
not by editing the script.

**Codex — none.** § Codex says why, and `docs/codex.md` § Permissions has the detail.

## Autonomous agent

`maestro:go` on an issue has Maestro (`OSS-Ventures/oss-maestro`) build it and
open a pull request, which it never merges; onboarding a project is
`docs/maestro.md`. `.maestro.yml` is the only source of what a run may write
(`docs/agent-loop.md` § `.maestro.yml` is the one source of the path lists). This
section is the contract this repo holds a brief and a run to.

**`maestro:go` is the human's authorisation of an issue body as it stands.**
Maestro freezes the body when the label lands, so `/specify` asks before applying
it and edits through `.github/scripts/issue-edit`, which refuses while a run
holds the issue.

### A `maestro:go` issue is a lot brief, plus its tests

The five fields of step 2's lot brief — the goal, the files it owns, the files
it may read, the seams it must honour, the tests it must land — plus, as
`/specify` writes them and Maestro checks at admission (`docs/maestro.md`):

- **`## Tests to land`, naming actual cases.** No section, or one with nothing
  under it, and Maestro refuses the issue before any spend.
- **`## Reproduction`, exactly, when the change fixes a bug.** That heading with
  content under it owes a RED run: the bug reproduced as a failing test first. A
  heading that only resembles it (`## Repro`, `### Reproduction`, `## Steps to
  reproduce`), or a second one, is refused. The one exception is step 9's
  French block, whose `### Reproduction` mirrors an English `## Reproduction`
  that has content. Whether a RED run is owed is the human's: nothing the model
  writes switches it off.

**An epic is built by the same label.** An issue with GitHub sub-issues, or
titled `epic:` with a `## Tasks` checklist of `#n` lines, builds every ready lot
it names, in waves, as one pull request; each lot is its own issue carrying the
brief above plus `### Owns`, and the epic's body carries no `## Reproduction`
(`docs/agent-loop.md` § Epic mode). **One `maestro:go` issue is one pull
request; a plan spanning several pull requests is an epic.**

**On a Maestro pull request the closing lines are Maestro's**, and after any
merge `close-done-issues.yml` closes what GitHub's own keywords miss
(`docs/agent-loop.md` § Closing the issue).

### Before a bot pull request merges

- **Merging is the human's**, as for any pull request (step 10). The pull
  request's `Closes` lines take effect only through that merge, so reading them
  is part of deciding it.
- **A green gate on a bot pull request is not evidence.** The agent writes the
  tests, and a test runner's configuration lives in the test root it may write
  — a three-line `conftest.py` makes a failing suite exit 0. Read the test and
  configuration files the diff adds.
- **A bot pull request on any row of the § full-review threshold, size rows
  included, and every epic's assembled diff, gets a `full-review` before it
  merges**, driven by a human: the agent wrote its own tests, so a size row
  that only offers on a human's change runs on a bot's. The review Maestro runs
  before it publishes is where that review starts, and does not count as one.

### The write boundary

**A run may write only what `.maestro.yml`'s `write_paths` grants**, and
`deny_paths` wins over it, by Maestro's matching rules; `write_paths` ships unfilled and
`deny_paths` ships filled with the core names, so a fresh clone's run can write
nothing until the project fills in its source and test roots. `.github/agent-write-boundary` answers "will Maestro refuse these
paths?" for `/specify` and `make spec-check`, with a built-in core unioned with
`deny_paths` that no config can grant: at the root, the gate (`Makefile` and its
shadows, `skeleton.mk`, `.skeleton/`) and `.maestro.yml`; at every depth, what
steers git, CI or an agent (`.gitattributes`, `AGENTS.md`, `CLAUDE.md` and their
override siblings, `.github/`, `.githooks/`, `.claude/`, `.codex/`, `.agents/`,
OpenCode's config) — the leading dot required, so an ordinary `src/claude/`
package is untouched. Names compare NFKC-then-casefolded, and the boundary fails
closed: a config it cannot read, or a missing PyYAML, is exit 2, never a pass.

**Maestro's publisher knows only `deny_paths`**, so
`.github/scripts/maestro-config-check`, run by `make harness`, requires every core
name there. The migration checks are `publish_checks`, which Maestro runs from the
default branch's tree, never the candidate's (`docs/agent-loop.md` § Append-only
migration directories). The escapes that shaped these: the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md).

## Keeping this file current

Update `AGENTS.md` whenever a change affects how agents work with the project —
new env vars, new commands, new structure, changed conventions. Rewrite the
affected section as a clean whole; docs land in the same commit as the code.
Reference detail belongs in `docs/*`; conventions belong here.

**In a project, that means § Project.** This block is the skeleton's, and a
change to it is made in oss-skeleton and arrives through `.skeleton/sync` — an
edit here is reverted by the next sync and fails `make harness` until then.

**A convention change is mirrored where it is enforced.** In the skeleton, into
`.claude/agents/` (the reviewer's checklist) and into any guard that already
enforces it, in the same commit, so the reviewer and the guard never enforce an
older rule than this file states — never a new hook for it (§ Hooks' ceiling).
In a project, a convention of its own lives in § Project; a mirror into the
skeleton's agents goes upstream, since `.claude/agents/` and `.claude/hooks/`
are skeleton-owned.

<!-- skeleton:end -->

