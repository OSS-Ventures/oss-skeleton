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
- **Decisions doc**: `<docs/project-decisions.md>` — this project's history, under the rule in § Docs map
- **Infrastructure doc**: `<docs/infrastructure.md>` — what is managed where, the deploy contract, rollback, and every resource deliberately left out of Terraform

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
would run `make all` on a bare runner (§ Port the skeleton into a project).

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

Nothing is merged by hand, because every file has one owner, and
`.skeleton/manifest` says which:

| Kind | On a sync | In the project |
| ---- | --------- | -------------- |
| **owned** — hooks, launchers, agents, skills, the lane's scripts and suites, the repository checks in `.github/scripts/`, `agent-resync.yml` and `close-done-issues.yml`, `skeleton.mk`, `.skeleton/` (the sync, the renderer, the templates, the merge helpers), the skeleton's docs, `docs/decisions.md` included | overwritten; deleted when the skeleton deletes it, unless it was edited here | never edited — a fix goes upstream |
| **rendered** — `gate.yml` and `agent-implement.yml` | regenerated from the owned template in `.skeleton/templates/` and the project's `.skeleton/project.json` | never edited — the change goes in `project.json`, then `make skeleton-render` |
| **merged-settings** — `.claude/settings.json` | every entry `.skeleton/required-settings.json` lists that is missing or altered is added; nothing of the project's is removed or reordered | the project's, beside the skeleton's required entries |
| **merged-codex** — `.codex/rules/default.rules` | the block between `# skeleton:begin` and `# skeleton:end` is replaced | everything below the block |
| **merged-gitignore** — `.gitignore` | the block of `.skeleton/required-gitignore`, between `# oss-skeleton:gitignore:begin` and `# oss-skeleton:gitignore:end` — markers of its own, so a section of the project's between generic `skeleton:` markers stays its own — is replaced where it is; a file without one gets it appended after its last line, every line of its own left in place; an absent file becomes the block alone | every line outside the block |
| **seeded** — `Makefile`, `CLAUDE.md`, `.codex/config.toml`, `.skeleton/project.json`, the lane's data files under `.github/`, `agent-warmup.yml`, `.maestro.yml` (`docs/agent-loop.md` § An external publisher: `.maestro.yml`) | copied only when absent; listed for a hand diff when the skeleton's copy differs | the project's |
| **`AGENTS.md`** | the block between the markers is replaced | everything outside the markers |

**A project changes its workflows in one file, `.skeleton/project.json`.**
Schema v1 is the header of `.skeleton/render`: a `toolchain.profiles` object —
`base`, required, and `gate`, `implementer`, `opencode`, `referee`,
each optional, each a list of typed steps, a `run` list of shell lines or a
`uses` action pinned by SHA with its tag — and `command_permissions`, the
`test`, `build` and `lint` command prefixes the lane's models are granted. Edit
it, run `make skeleton-render`, and commit the file with what it renders.
Every role's readiness flag is derived from it — a role is `configured` when
it renders a step, the test flag is true when `test` lists a prefix — never
set by hand (`docs/agent-loop.md` § Bootstrap, per repository). A hand edit of
a rendered workflow fails `make harness`, which re-renders and compares, and
the next sync would overwrite it anyway. `.skeleton/` is in the lane's write
boundary, so the model never edits the config its own workflows are rendered
from.

Everything is read from the skeleton's commit, never its working tree, so the
commit the lock records is the one whose bytes and modes were copied; the
checkout must still be clean, since only the commit travels. **Every file is
generated before the first write**: each rendered output, the merged settings,
the Codex rules and the `.gitignore` are produced in a preflight, so an invalid `project.json`
or a helper's refusal writes nothing. Each file is then staged inside the
target and moved into place, and a move that fails puts back every file moved
before it. **Every write stays inside the target, or nothing is
written**: before the first copy, the sync refuses a target that is not a
repository root, a symlink anywhere on the path of a file it would write, a path
it would write that the target's git ignores (it would never be committed), and
a machine with neither `shasum` nor `sha256sum`, anything other than a file
where a file is written or other than a directory above it, and a file the
skeleton renamed by case only — on a case-insensitive filesystem git cannot
see that rename, so the sync prints the one `git mv -f` to run first. A seeded
file the project keeps as a symlink is left alone and listed; a symlink on the
path of `project.json` or of a merged file is refused, written or not, because
`--check` refuses to judge a file outside the repository. A skeleton-deleted
file is removed only when it is tracked here and still holds the skeleton's
bytes. It writes `.skeleton/lock`: that commit, and per owned file and rendered
output its hash and executable bit, plus a hash of the block — and keeps the
skeleton's own Codex rules, locked, at `.skeleton/upstream/.codex/rules/default.rules`.

`make harness` runs `.skeleton/sync --check`, which fails on any of these
changed here — the edit the next sync would silently revert: an owned file or
the block edited; a rendered output that is not what `project.json` renders,
or whose mode changed; `.claude/settings.json` missing or altering a required
entry, or setting `disableAllHooks`; the Codex block differing from the
upstream copy; the `.gitignore` block missing, or differing from
`.skeleton/required-gitignore`. A template copy carries no lock, so its first sync is what turns
the owned-file check on; the generated files are checked from the first copy.

The bounds, stated rather than discovered:

- **The first sync of an older project is not hands-free.** Its `Makefile`
  predates `skeleton.mk` and carries the gate machinery itself: the sync says
  so, naming the targets of its own that `skeleton.mk` now defines and the
  `PARALLEL` its gate steps make (never `test`, which `coverage` runs); the
  fix is once — delete those targets, add `include skeleton.mk`. A first
  sync ends with the steps no sync can take: `core.hooksPath`, the `Makefile`,
  § Project, `make doctor`. A project `CLAUDE.md` is named only when it does
  not import `@AGENTS.md`, never listed for a hand diff.
  Its own entries in `docs/decisions.md`, now skeleton-owned, move to the
  decisions doc § Project names.
- **The first sync to render a hand-kept workflow refuses.** A `gate.yml` or
  `agent-implement.yml` the project filled in by hand would be replaced by
  whatever `project.json` renders, so the sync refuses — writing nothing —
  unless the file already renders the same, was rendered before, or still
  holds the bytes of a skeleton commit. The way through is once: write the
  file's toolchain steps and grants into `.skeleton/project.json` (an empty
  profile for a project that installs nothing), diff a render against the
  file, then sync again with `--adopt-rendered`, which needs the project's own
  `project.json` and names each file it adopted. A shallow skeleton clone
  cannot prove a file is a skeleton copy, and says so.
- **Schema v1 is one runner, one root, no matrix.** Each role is one list of
  steps on `ubuntu-latest`; a project needing a build matrix, several runners
  or a toolchain per subdirectory beyond a step's `cwd` is outside it, and the
  schema is versioned to grow. No step may set `env`, `if`, `permissions`,
  `continue-on-error`, `shell` or `working-directory`, or carry a `${{`
  expression: the renderer writes every condition itself.
- **The gate jobs cache nothing.** `base` and `gate` are what every leg of
  the final gate runs around model-written code, and a cache saved in a leg
  would be restored by later runs, so those profiles refuse `actions/cache`, a
  `cache` or `cache-dependency-path` input, and an action known to cache by
  default unless the step turns it off. That last list
  (`CACHE_ON_BY_DEFAULT` in `.skeleton/render`) is the defaults the renderer
  knows, a bound and not proof that no other action caches. `gate.yml`'s gate
  job renders the same two profiles, so it does not cache either.
- **The `Makefile` and the seeded data stay the project's**, so a skeleton
  change to one arrives as a hand diff: the `PARALLEL` naming `harness-linux`
  in place of `harness` (§ Gate) is one. What the skeleton needs of the
  `Makefile` is two lines, `include skeleton.mk` and a `PARALLEL`: the sync
  says which is missing. A `Makefile` carrying both differs from the
  skeleton's on every sync by design, so it is listed only when the
  skeleton's own `Makefile` changed since the commit `.skeleton/lock` names,
  and then as that change, `git diff <old>..<new> -- Makefile` in the
  skeleton; a project with no lock yet gets the whole-file comparison. Changes to the lane's job graph do
  not: they arrive in the templates, and the sync renders them with the
  project's config (`docs/agent-loop.md` § Upgrading a synced project). The
  lane's GitHub App and its environment are still set up once, by a human
  (`docs/agent-loop.md` § The GitHub App).
- **The `.gitignore` block is what every clone must ignore**: `worktrees/`,
  where `make lot` copies the env files with their credentials; `.env` and
  `.env.*` but `.env.example`; Terraform state, variables and saved plans;
  the per-clone `.claude/settings.local.json`, `.codegraph/` and
  `.codex-runs/`; bytecode and `.DS_Store`. Git reads a `.gitignore` top to
  bottom and the last matching line wins, so the block, appended after a
  project's own lines, wins over every one of them, and the sync lists each
  negation it left above the block, and each tracked file the block now
  matches — git keeps tracking it, but a new file like it would be ignored.
  A project line that must win over the block — a negation un-ignoring a file
  it ignores — goes below the end marker, where it is the project's call and
  `--check` stays green.
- **An `AGENTS.md` without markers gets § Project and the block appended**,
  since the block points at § Project. A project that hand-merged the skeleton
  before moves its own values into § Project and deletes its old copy once,
  after the first sync.

## Docs map

Reference detail lives in `docs/`. `AGENTS.md` stays lean and points here — if a
section of this file is growing into reference material, it belongs in a doc.

| Doc | Covers |
| --- | ------ |
| `docs/codex.md` | Codex CLI behaviour, the launcher's contract, the plan gate's three legs |
| `docs/decisions.md` | What was tried, what replaced it, why — the history this file does not carry |
| `docs/guards.md` | How the three guard layers work, what the permission matcher actually matches, the named gaps |
| `docs/secret-dump-guard.md` | The hook that refuses a command printing a credential file, and the `Read` deny list beside it |
| `docs/maestro.md` | Onboarding a project onto Maestro, the external publisher: what is shared, and the six steps per project |
| `docs/agent-loop.md` | The autonomous agent loop: bootstrap, the lane's GitHub App, which job holds which credential, which model runs where, the implementers, epic mode, review before publish, the migration check, keeping lane pull requests current, caps, token rotation, what is deliberately not guarded |

The project's own docs are listed in § Project docs.

**A decision that cost something to learn goes in a decisions doc**, not into
a paragraph here explaining what an earlier version got wrong — a skeleton rule's
in `docs/decisions.md`, upstream, a project's in the decisions doc § Project
names. This file tells an
agent what to do; a reader who wants to know why a rule has its shape goes there.
That split is what keeps this file readable as it accumulates rules.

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
(`/specify`, `.claude/skills/specify/`): brainstorm, the plan in lots, the Codex
challenge, then a fresh sub-agent auditing that nothing the human asked for was
dropped, then the epic and one issue per lot in the brief the agent lane
accepts, labelled `epic` and `lot` — refused before the first is filed when two
lots own a common file, which the lane would refuse too — then a second fresh
sub-agent, the built-in read-only `Plan` on Sonnet, auditing the issues as
filed against the human's own words, and a question whether to apply
`agent:go`, which it never applies unasked. Every decision in the plan was already the
human's while brainstorming, so filing it needs no second sign-off; the label
does, because it spends model time on the body as it stands. The audit is a
separate step from the challenge because the two ask different questions: the challenge attacks the design, the
audit checks the plan covers every ask, file, seam and unhappy path — and the
agent that wrote the plan reads what it meant, not what it wrote.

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
  same file. **The shared registry files stay the integrator's** — the barrel
  export, the router table, the schema index, the lockfile, the migration list.
  That is what stops "they both touch one file" collapsing a whole feature into
  a single lot: overlap on a registry is not architectural dependence.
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

**Always branch. Never commit to `main`.** Use a worktree when you need
isolation, which **parallel lots always do** (step 2), and only under
`<repo-root>/worktrees/<name>` — never `/tmp`, never `~/.worktrees`. **`make
lot name=<slug> n=<1..9> [base=<ref>]` makes one**: `worktrees/<slug>` on its
own branch `lot/<slug>`, since Git refuses to check one branch out twice. It
refuses before acting on a bad name or `n`, on an existing directory or branch,
and when `.env.lot` would not be ignored. **Remove it once its work is merged**
(step 10). Nothing else collects them: a differently-named lot next wave
collides with nothing and succeeds, so the stale trees accumulate under the
repo root, each holding a copy of the env files below.

**A worktree without the gitignored env files silently binds default ports**,
and you debug the wrong process, so `make lot` copies them in. **Each lot then
needs its own ports and its own database** — a straight copy hands every lot
the same values, and the second lot to run its tests binds a port the first
already holds, or truncates a table the first is asserting against. That
failure is intermittent, it blames whichever lot ran second, and § Gate says an
intermittent gate is worse than a slow one. So the copy drops the keys in
`LOT_ENV_STRIP` — by default the port and the database URL, `DEFAULT_STRIP` in
`.claude/bin/lot` — since env loaders are commonly first-wins and an appended
override would be dead, and writes `.env.lot` with
`LOT_NAME`, `LOT_N` and `LOT_PORT_OFFSET`. The project's own isolation — a
database per lot, ports from the offset — goes in `LOT_HOOK_CREATE` and
`LOT_HOOK_REMOVE`, run with `LOT_NAME`, `LOT_N`, `LOT_PORT_OFFSET` and
`LOT_DIR` exported; § Project lists the per-lot overrides. Without a create
hook the stripped keys are absent, the app falls back to its defaults, and
`make lot` says so. `n` is what keeps two lots' ports apart: `make lot-list`
shows each live lot's `n` and warns when two share one. If the lots cannot be
made disjoint, **they do not run their tests at once** — build in parallel,
test in sequence, and say so in the brief. Run every command from inside the
worktree, and **hand the developer the absolute path** `make lot` prints:
`cd /abs/path/to/worktree && …`.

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
builds in its own worktree and on its own branch** (step 1). Exclusive file
ownership does not make a shared tree safe: formatters, generators, snapshots,
lockfiles, build directories and any whole-repo test run all cross lot lines, and
a RED test that failed because a neighbour is half-written is evidence of
nothing.

**An agent that cannot run lots at once does not pay for them.** It builds them
in sequence, in one tree, and reviews the assembled diff — no worktree per lot,
no brief, no lot review. That machinery is the price of parallelism; buying it
without the parallelism is pure cost.

A lot brief carries five things — the goal, the files it owns, the files it may
read, the seams it must honour, and the tests it must land. **A lot that finds a
seam wrong stops and says so**; it never changes the seam itself. The integrator
changes it and re-briefs, because a seam quietly adapted in one lot is a break in
another, discovered later and further away. A lot runs the step 3 targets that
mean something in a partial tree — its own tests — and no more: a whole-repo
typecheck in a worktree missing another lot's files fails for reasons that are
not the lot's.

**The integrator merges each lot into the feature branch; the commit that lands
the feature is still written by hand, at step 7.** The builder commits its own
lot, which § Sub-agents allows as narrative-free git: a lot commit is a ref for
the lot review to diff against, and the message that explains the change is
written once, by the agent holding the plan. **Those commits are squashed into it
at step 7**, so what reaches `main` is the hand-written commit and not a row of
narrative-free refs — otherwise the feature's whole history is the hollow
messages § Sub-agents exempted them from writing, and step 7 has nothing left to
commit. **The gate runs once, at step 7, on the integrated tree**, which § Gate
says in full.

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

**Not `make all`.** That runs exactly once per commit, at step 7, on the tree
being committed. Running the whole gate here buys nothing: steps 4 to 6 change
the tree afterwards, so this run would be superseded before it mattered, and a
gate people run three times per commit is a gate people start skipping.

**Assume CI gates nothing until you have read the workflow files and confirmed
otherwise** — jobs gated on a label, on a branch, or on a path filter do not run
on your PR, and a suite that exists is not a suite that ran. § Project records
what CI gates here; state what actually gates this change.

### 4. Review and fix the source

§ Review cycle, on the source alone. **Docs come after, at step 6** — writing
them before the review means every surviving finding invalidates a paragraph,
and the next cycle then finds the stale paragraph rather than a defect. That is
the prose treadmill `docs/decisions.md` records, and its cause is the order of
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
every referenced `docs/*.md` exists, every documented self-test script exists.
A dangling pointer fails CI.

**What no script checks is whether a sentence is true**, and that is the failure
this repo suffers from most. It stays yours, under the two prose rules in
§ Conventions: a quoted figure carries the command that produced it, and a
"because X" is checked against X before it is written.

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

**Then name the tasks it delivers**, on the line after the link — the issue's
checklist items, in the words the issue uses:

```markdown
Refs #<n> — delivers "<one checklist item, in the issue's words>" and "<the next>"
```

One line, **never a copy of the checklist**: the issue holds the list, the PR
says which of it just landed. Two lists are two things to keep in sync, which is
the same objection step 1 makes to an issue that only restates one PR. What this
buys is step 10 ticking without re-reading the diff to guess what got done.

A PR that delivers no whole task says that instead. It is not a problem to fix
in the PR — it means a task was cut too coarse, and seeing it is how the next
plan cuts better.

The link goes in the **PR body, not the commit message** — step 7 still forbids
an issue-reference footer, and the two rules are one decision, not a
contradiction. Commits describe a change, the PR describes the work, the issue
holds the plan. Keeping them separate is what lets a commit be cherry-picked or
reverted without dragging a stale issue number into a history where it means
nothing.

### 10. Land

**Never merge the PR. The human does, and only when they say so.** Not when the
gate is green, not when the reviews came back clean, not when the PR "is
obviously ready" — those make it *mergeable*, which is a different question from
whether it should merge now. Open it, report it, and stop. A standing "merge it
when it's green" from the human is the only thing that changes this, and it lasts
for the change it was given for, not for the next one.

The lot merges of step 2 are **not** this and need no permission: a lot branch
into the feature branch is internal plumbing on a branch nobody else has. The
line is `main` — everything before it is yours, the crossing is theirs. Closing a
PR is theirs too, for the same reason: it ends the record.

**A merged PR whose plan is delivered leaves no open issue.** The issue is the
record that the work landed; leaving it open says the opposite. Everything below
happens *after* the human merges.

**Three things happen to the issue, and only the first is ever automatic.** The
step exists because the other two are not, and because the first one arriving on
its own is what makes them easy to forget:

- **Its state.** `Closes #<n>` — GitHub closes the issue when the PR merges into
  the default branch, so there is nothing to do to the state. `Refs #<n>` closes
  nothing, by design: after that merge, **look at the issue and decide** — fully
  delivered → close it; work remaining → leave it open.
- **Its checklist.** Tick the tasks the PR delivered, the ones its body named
  (step 9), and only those. This is the moment step 1's *tick it when it is
  merged* refers to, and it is the one part of the record nothing else in this
  pipeline produces. An unticked checklist on a half-delivered issue reads as no
  progress at all, which is worse than having no checklist.
- **Its comment.** Always, on every issue a merge touched — closed or still
  open, `Closes` or `Refs`. A state change is not a record: it says the issue
  ended, never what landed.

**Never silently, and not the same command in both cases.** Reaching for `close`
on an issue GitHub already closed is the usual slip:

```bash
gh issue comment <n> --body-file <file>          # already closed by `Closes`, or staying open
gh issue close   <n> --comment "$(cat <file>)"   # you are the one closing it, after `Refs`
```

The second is inline where step 1 and step 9 forbid it, because `gh issue close`
has no `--body-file`. That is the flag's limit and not an exception to the rule —
the body is still written to a file first, so the two paths carry the same text.

One short paragraph either way: what landed, which PRs delivered it, and anything
the plan promised that was dropped or deferred, with the reason. On an issue
staying open, add what is left. An issue that closes without a word ends the
record mid-sentence, and the plan it held is exactly what the next reader came
for.

Two failures, opposite and both easy: **closing an issue a merge only partly
delivered**, because a PR merging feels like finishing; and **leaving a delivered
issue open** because the interesting part is over. Read the issue against what
actually shipped, not against how done the work feels.

**`Closes` is a hazard as much as a convenience**, and it is the first failure
arriving by itself: GitHub acts on the keyword, not on the work. A `Closes` that
should have been a `Refs` shuts a live plan the moment the PR merges, nothing
warns you, and the checklist it was holding stops being anywhere a reader looks.
So the keyword is chosen at step 9 against what the PR actually finishes — and if
it was chosen wrong, reopening the issue is part of this step. **On a lane pull
request the keyword is the lane's**, chosen by the rules in `docs/agent-loop.md`
§ Closing the issue rather than by step 9; reopening one it got wrong is still
part of this step.

**Then clean up, in the same sitting.** A merged PR leaves the feature branch and
every `lot/*` branch and worktree it spawned, and nothing collects them:

```bash
make lot-list                                  # the lots still checked out
make lot-remove name=<slug>                    # per lot: its remove hook, worktree and branch
git push origin --delete <feature-branch>
```

`make lot-remove` runs `LOT_HOOK_REMOVE` first, then removes the worktree and
the branch. It refuses a lot you are standing in, one with uncommitted changes,
one not merged into your `HEAD`, and a directory git does not register as a
worktree; discarding unmerged work is a `git branch -D` the human types.

Do it whoever merged — a sub-agent that merged its own lot, or the integrator
after the PR. Two reasons it is a step and not housekeeping: a stale worktree
holds a copy of the env files with real credentials in it, and the next
feature's `make lot` refuses any name that survived, which is a confusing
failure far from its cause. `make lot-list` reporting no lot is the check that
this step actually happened.

## Gate

**`make all` is the gate.** One target, in every project, that replays what CI
replays. Fill it in first — an unrun gate reported as green is the failure this
repo cares most about preventing.

**Two files, two owners.** The `Makefile` is the project's: `PARALLEL` and the
step targets below, each a placeholder until filled in. It includes
`skeleton.mk`, which is the skeleton's and holds the machinery — `all`,
`gate-ready`, `gate-targets`, `gate-unit`, `doctor`, `harness`, `harness-linux`,
`skeleton-render`, the `lot` targets of step 1 and the two repository checks
below — so a sync updates it without touching a project command.

| Step     | Command                        |
| -------- | ------------------------------ |
| Lint     | `make lint`                    |
| Types    | `make types`                   |
| Tests    | `make test`                    |
| Coverage | `make coverage`                |
| IaC      | `make iac` — `fmt -check` + `validate` |
| Harness  | `make harness` — the guard suites, filled in already, the doc-link check among them, all at once through `.github/scripts/run-parallel`, the regression suite as `HARNESS_SHARDS` shards (default 4; a whole number from 1 to 999 or refused, and no more than the suite has tests, or the surplus shards fail), the Python the skeleton owns — `.py` files and python-shebang scripts, by its lock or manifest, never the project's own — under ruff's default rules when `ruff` is on `PATH`, a skip line when it is not; native, and the target CI's `harness` job runs |
| Harness under Linux | `make harness-linux` — `make harness` natively on a Linux host, and elsewhere in a digest-pinned `ubuntu:24.04` container: Docker required on a Mac, a refusal without it |
| Doc links | `make check-docs` — every relative markdown link resolves, case-checked; anchors are not checked |
| Action pins | `make check-actions` — every action pinned to a commit SHA with a `# <tag>` comment, the tag resolved when `gh` is logged in and said when it is not |
| Setup    | `make doctor` — not part of the gate; see § Setup |
| Workflows | `make skeleton-render` — not part of the gate: regenerates `gate.yml` and `agent-implement.yml` from `.skeleton/project.json` (§ Port the skeleton into a project); `make harness` fails while they differ from what it renders |
| **All**  | **`make all`** — the targets `PARALLEL` lists, in parallel: Lint, Types, Coverage, IaC and Harness under Linux as shipped |

`Tests` is absent from `make all` on purpose: `Coverage` runs the same suite with
the threshold attached, so listing both would run it twice. `Tests` is for the
tight loop of step 3, where the coverage pass is dead weight.

The individual rows are for the tight loop while writing; `make all` is what
authorises a commit.

**`make all` runs the guard suites under Linux; `make harness` stays native.**
Linux caps a single argv string (`MAX_ARG_STRLEN`) where macOS caps only the
argv as a whole, so a suite can pass on a Mac and fail on CI's Ubuntu runner, and the gate
that authorises a commit would have run it on the wrong kernel. On a Linux host
— CI, the lane's final gate — `harness-linux` runs `make harness` directly,
since that is already the kernel in question. Elsewhere it builds the image
`.github/scripts/harness-linux.Dockerfile` describes, layer-cached, and runs
the suites in it by the image ID the build printed, never by the tag every
worktree of the clone shares. No Docker, or a daemon that does not answer, is a
refusal naming `make harness`, never a fallback to the native run, which would
report green over exactly the check that did not run. `docs/decisions.md` has
the reasoning.

**`make all` runs once per commit, at step 7.** Not at step 3, not after each
review fix. Once, on the tree being committed — that is the only run whose result
means anything, and every extra one costs the same minutes while proving nothing
new. A gate run three times per commit is a gate people start skipping, and then
the flag they reach for is the one `dangerous-actions-blocker.sh` exists to
refuse.

A second commit gets a second run. That is not the gate running twice; that is
two commits.

**Building in lots is the one exception.** Nothing on a lot branch is gated, nor
is the integrator's merge of each wave into the feature branch: those are refs
and fixes on the way to a delivery, not the delivery. The run of record stays the
one on the integrated tree at step 7. Gating a lot commit would run the whole
suite against a tree missing the other lots, which fails for reasons no lot can
fix; gating each wave would run it once
per wave on a feature that is not finished, which is the "gate people start
skipping" above, arrived at from the other direction.

**Everything that can run at once does.** The gate runs once per commit, so the
only thing left worth optimising is how long that once takes. `make all` recurses
with `-j`, so the parallelism is the default rather than a flag someone has to
remember (the measurement is in `docs/decisions.md`).

Move a target out of `PARALLEL` in the `Makefile` the moment it contends for a
real resource — a fixed port, a test database, a shared build directory, a
lockfile. Two targets writing the same path do not fail cleanly; they fail
intermittently, and an intermittent gate is worse than a slow one.

**`PARALLEL` lists plain target names, at least one, and never `all`.**
`make all` hands `PARALLEL` to a recursive `$(MAKE)` as its goals, so where
the `Makefile` defines it does not matter, but a `PARALLEL` naming no goal —
empty, undefined, or only `X=1` or `-k` — leaves that make running the
default goal: `all` again, a recursion, when the `include` comes first, or
else the project's first target, after which `all` reported every step
passed. And `make gate-ready` would call a gate with nothing in it ready. So
every target that reads `PARALLEL` — `all`, `gate-ready`, `gate-targets`,
`gate-unit` — refuses an empty one, or a word that is not a plain target
name, with one line naming the fix; `all` refuses being reached again inside
its own recursive make, as through a target depending on it; and `make
doctor` reports an unusable `PARALLEL` as a `✗`.
`gate.yml` then skips `make all` as it does an unfilled gate, and the agent
lane refuses before any model.

**`PARALLEL` is the project's whole say over `make all`.** The agent lane's
final gate runs one runner per target `PARALLEL` lists (`docs/agent-loop.md`
§ The final gate, on the default branch being published), so a `Makefile`
that extends `all` itself — a prerequisite added to it, or a recipe
overriding skeleton.mk's — is outside the contract: `gate.yml` would run the
extension and the final gate would not. Put what the gate needs in
`PARALLEL`.

A parallel failure prints **every** broken target rather than stopping at the
first, which is what you want from a gate. The cost is interleaved output:
`--output-sync` arrived in GNU make 4.0 and macOS ships 3.81, so `skeleton.mk`
detects it and uses it when present. `brew install make && gmake all` is how to
get readable parallel output on a Mac.

The `Makefile` ships with every **placeholder** target failing until it is
filled in, and `make all` on a fresh clone is red on purpose. A gate that passes
because nobody wrote it yet is exactly the "unrun gate reported as green" above,
and a red one is the correct answer to "is this project's gate ready?".
`harness` and `harness-linux` are the targets that need no filling in — they run
this repo's own guard suites — so they are green from the first copy, the
second wherever Docker runs or the host is Linux.

**On this skeleton itself, `make harness` green authorises a commit**; `make all`
is still run at step 7 and reported red on the unfilled placeholders, as designed.

**CI calls `make all` too.** Not a job that happens to run the same tools — the
same target, so the two cannot drift. A CI config that re-lists the steps will
disagree with the Makefile eventually, and it will disagree silently, in the
direction of CI being greener than your machine. `.github/workflows/gate.yml`
ships with two gate jobs, `make harness` and `make all`, and names no gate step
of its own beyond installing the one Python library `make harness` imports and
a runner image cannot be assumed to ship. The toolchain `make all` needs is
rendered into the `gate` job from `.skeleton/project.json`'s `base` and `gate`
profiles — `gate.yml` is generated, so that is where the setup steps live. Its third job, `action pins`, is the
one exception, because it needs a token a make target cannot assume: it runs
the pin verifier with `--require-resolution` and `GITHUB_TOKEN` on that step
alone, so a tag comment that does not resolve to its SHA fails in CI where a
local run only says it could not check. On a human pull request it runs that
pull request's own copy of the script, which is trusted through review; the
lane cannot write it.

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
  so CI enforces it — § Project names where.
- Never weaken a test, delete an assertion, or soften a guard to make the gate
  pass. That is the fix inverted.
- Tests are hermetic: no real network, no real model calls, no shared mutable
  state between tests. A test that *can* reach a live service is non-hermetic
  even if today's fixture happens to keep it unreachable.
- Coverage is a floor, not a target. 80% of meaningless assertions is 0%.
- Structure a test Arrange-Act-Assert, and name it for the behavior it pins
  (`returns empty array when no rows match`), never for the function under test
  (`test getRows`) — the name is what a failure report shows first.

## Conventions

- Immutability by default: return new values, do not mutate inputs.
- Files stay focused (~400 lines, 800 hard max); organize by feature, not by type.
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
- No secrets in source. Config through one typed module, never scattered
  `process.env` / `os.environ` reads.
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
- Conventional commit types: `feat:`, `fix:`, `refactor:`, `docs:`, `test:`,
  `chore:`, `perf:`, `ci:`. Git rules live in pipeline step 7.

## Security

Checked at review time by `oss-reviewer`'s context-loading table
(§ Review cycle) — auth/tokens/crypto, an HTTP route's middleware chain, a
database query — not by a second, separately-run checklist that nobody
actually re-reads before committing. The substance of that table, so a human
skimming a diff has it without opening the agent file:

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
| `apply` | **Only through `.claude/bin/tf-apply`** — you plan, the human confirms the digest, you run it. § Applying |
| `destroy`, `state rm/mv/push` | Confirm the exact target with the human first, then run |

`fmt` and `validate` belong in the gate. State files are never committed and
never hand-edited — the `state` subcommands exist for that.

### Applying

**Apply through `.claude/bin/tf-apply`, never `terraform apply` directly** —
and **from the Terraform working directory**, which is the one the plan store is
keyed on. This file puts the config in `terraform/`, so the launcher is one
level up from where you run it:

```bash
cd terraform
../.claude/bin/tf-apply plan            # prints the diff, and a sha256 of the plan
../.claude/bin/tf-apply run sha256:<…>  # applies exactly that plan, once
```

Both relative forms are allowlisted for `plan` and `check` (§ Codex) — this one
and the root-relative `.claude/bin/tf-apply` a project keeping its config at the
top level would use. A prefix rule cannot hold a machine-specific absolute path,
so a Terraform root at any other depth prompts rather than matching, which is
the safe direction. The `run` line `plan` prints for you is absolute and works
from anywhere; `run` is on neither allowlist regardless.

**The digest is the whole mechanism.** At the moment a command runs, the only
channel to the human is a permission dialog showing a command string.
`terraform apply tfplan` names a filename any file could occupy;
`run sha256:<…>` names the plan. So `plan` prints `terraform show` and the
plan's digest, and the human confirms the command carrying that digest.

`run` **moves** the plan into a directory made for that run alone, and that one
move does three jobs: `mv` is atomic, so exactly one concurrent caller wins it;
the source is gone, so nothing can rewrite the file between the hash and the
apply; and the directory is deleted on exit, so no cleartext plan outlives the
command. It then re-hashes what it moved and refuses if the digest changed.

**Both paths refuse `TF_CLI_ARGS*`** — those inject flags the approved command
never showed. Terraform does not reject them on a saved-plan apply — each of
`-refresh=false`, `-target`, `-replace`, `-destroy` and `-lock=false` was
measured applying a saved plan without complaint on v1.15.5, and `-target` was
measured being *ignored* (both resources created) — so nothing downstream would
catch an injected flag. **`run` also refuses any argument after the digest**, for the same reason
in miniature — the dialog shows every token of the command, and reading one of
them while obeying the rest is the failure this launcher exists to prevent.

`plan` refuses three groups, in either spelling: `-out`, which decides where the
cleartext plan lands; `-state`, `-state-out` and `-backup`, which redirect state
that `run` cannot carry through to the apply, so the apply would land in the
default state file; and `-detailed-exitcode`, which makes a success exit 2.

**Nothing enforces any of this, and the honesty matters more than the slogan.**
No hook blocks a bare `terraform apply` — `dangerous-actions-blocker.sh` passes
it, and `apply` is absent from both allowlists so it costs one permission dialog
showing a filename. `tf-apply` is the path worth taking, not a wall (§ Hooks: a
guard claiming a surface it does not cover is worse than one with a stated
bound).

**One bound worth naming: a destroy *plan* is auto-approved.** The allowlists
grant `tf-apply plan:*`, and `-destroy` is a plan argument like any other, so
`tf-apply plan -destroy` needs no dialog. That is deliberate — the diff is read
and the digest confirmed exactly as for any other plan. The rule in § Commands
— confirm the exact target with the human first — bites on the apply, which is
`run`, which prompts.

**What it guards, and what it does not.** It guards the **mistake**: applying a
plan other than the one that was read, applying the same approval twice, leaving
a cleartext plan behind. It is **not** an adversarial boundary — the plan lives
in the invoking user's own temp directory, and anyone who is that user can run
`terraform apply` directly. It does not establish that the human read the diff;
nothing local can. And it says nothing about approver identity, policy checks,
prod-versus-preview or CI: a project adding those is adding a deployment system,
and names it in the infrastructure doc § Project points to.

**It deliberately does not pin the workspace, a cloud identity, or the Terraform
environment.** An earlier version did all three and each layer produced defects
of its own. What Terraform covers instead was measured, not assumed, because a
first draft of this paragraph got all three claims wrong:

- **the workspace** — Terraform hard-refuses a saved plan from another one
  (*"The plan file describes changes to the "dev" workspace, but the "prod"
  workspace is currently in use"*). It does **not** show in the diff: `terraform
  show` never names the workspace, and two workspaces' diffs of the same config
  are byte-identical.
- **a second apply of the same plan** — refused as `Error: Saved plan is stale`,
  the serial check. The state *lock* covers only concurrent applies, which is
  what the `mv` above is for.
- **a cold plan** — refused only if the state serial actually moved. An old plan
  against unmoved state applies cleanly, which is why `plan` reaps abandoned
  plans older than a day on any invocation — `run` included, so it can reap the
  plan it was about to apply, and its refusal says so.

**Directory, not workspace, is the one that needed pinning.** Terraform state is
directory-scoped, so a plan read in `terraform/` and applied from the repo root
lands in the wrong state file at exit 0 — and the next plan proposes the resource
again. Nothing in Terraform catches it. The plan store is keyed on the working
directory, so a plan is simply not found from anywhere else.

`docs/decisions.md` carries the count and the reasoning.

A saved plan carries the same plaintext values `.gitignore` refuses `tfstate`
for. `tf-apply` keeps it outside the tree at mode 600, deletes it when the apply
returns whatever the apply did, and reaps plans older than a day on any
invocation — the abandoned ones, where the human read a diff and asked for a
change instead of running it. The threshold is `-mmin +1440`, not `-mtime +1`:
the latter matches only beyond two whole days on BSD and GNU alike, so a plan
aged 24 to 48 hours survived a guarantee written as one day.

**Two cleartext paths the reaper cannot see**, stated rather than implied: a
staging file from a `plan` killed between writing and naming, and a run
directory from a `run` killed mid-apply. The `EXIT` trap covers TERM, INT and
HUP, so reaching either takes SIGKILL, an OOM kill or power loss — and the
default location under `$TMPDIR` is cleared by the system where a
`TF_APPLY_DIR` pointing somewhere persistent is not.

### Drift and exceptions

A plan showing changes nobody made is **drift**. Report it with the diff; do not
quietly apply it away — the reason it drifted usually matters more than the
drift.

Anything deliberately left unmanaged (per-PR preview environments are the common
case) is named in the infrastructure doc § Project points to, with the reason it
is an exception. An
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
| Spec & plan (step 1) | most capable | **Fable** — `claude-fable-5-1` |
| Build (step 2) | most capable, and **delegated** | an **Opus** sub-agent **per lot**, in parallel, not done inline |
| Code review (step 4) | matched to the diff, **and not the agent that built it** | `oss-reviewer` **and** the Codex reviewer, cross-challenged; the Claude side is Opus by default, Sonnet where § Reviewer tiers says so, driven by the main agent |

The last two rows carry the part that is not about cost: the agent that built the
slice is never the agent that reviews it.

**Fan-out is cheap on purpose.** Searching a tree, listing call sites,
summarising a file: the cheaper model is the default because nothing in that work
has been *shown* to need the dearer one. That is a cost policy, deliberately not
a claim about what Opus would return — no benchmark backs one, and § Conventions
would want the population and the instrument if it did.

**Build is delegated.** An Opus sub-agent implements the slice; the main agent
holds the plan, the seams, the diff and the decisions. One sub-agent **per lot**
(step 1), and **a wave is spawned in a single message** — sub-agents launched one
call at a time run one at a time, which is the whole difference between a plan
written for parallelism and a plan that merely permits it. Keeping the
implementer separate from the reviewer is half the point, and the review row
below is the other half. Skip the delegation for a one-line or purely mechanical
edit, where the handoff costs more than the work.

**Any code-writing sub-agent works in its own worktree, lot or not.** Step 2
already isolates a lot this way; the same holds for an ad-hoc `Agent` dispatch
outside the lot machinery — create or point it at a worktree under
`<repo-root>/worktrees/<name>`, from an explicit `<base>` (step 1), before it
edits or commits anything. The tool's own `isolation:"worktree"`/`"remote"`
flags don't substitute for this out of the box: by default they branch from the
default branch rather than your own HEAD, and `"worktree"` lands outside the one
location this repo ignores and cleans up, with none of the env/port setup above.
A dispatched sub-agent inherits no isolation of its own — `fork` included, since
it can run in the background while the parent keeps editing the same shared
checkout: left there, it can collide with whatever else is in flight — a commit
from another session picked up by mistake on the sub-agent's own branch, then
overwritten on its own force-push. Merge its worktree back exactly as a lot's
(step 2): a narrative-free commit on its own branch, folded into the branch you
are actually working on, by you.

**The review runs in a sub-agent; the judgement around it does not.** Step 4
spawns `oss-reviewer`, so of course that part is delegated — what stays with the
main agent is everything the sub-agent must not decide:

- **which depth** — ordinary cycle or `full-review`;
- **which tier** the Claude reviewer runs at (§ Reviewer tiers) — a reviewer
  picking its own model is picking how hard its own work gets looked at;
- **which findings survive** — every one is a claim to verify against the real
  code, and a reviewer is a bad judge of its own claim;
- **whether another cycle is owed** (§ Review cycle).

Two things follow. The agent that *built* the slice is never the agent that
reviews it — that is half the reason step 2 is delegated at all. And no sub-agent
decides how hard its own work gets looked at, because that is the same
self-classification § Review cycle already refuses when it says to read the
re-review decision off the shape of the diff rather than off the fixer's account
of their own fix.

- **Ordinary review cycle** (§ Review cycle) — the default, for a small change
  that was not built in lots.
- **`full-review`** — **standing for anything built in lots**, with no door to
  come through: once per lot, once on the assembled diff (§ Review cycle). For
  anything else, three doors, all listed in § full-review: the user asked, the
  diff crosses the threshold there, or your own judgement says the change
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
  (§ Hooks); nothing catches a hollow message. **A lot commit is outside this**
  (step 2) — a ref with no narrative in it, like the bulk git below, and the
  commit that lands is still written here.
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

The ordinary cycle, for a change that was not built in lots. Driven directly,
not through a slash command: implement → spawn the
**oss-reviewer** sub-agent on the complete diff → challenge its findings against
the real code → fix what survives → repeat while a finished cycle still finds
something → freeze → docs → gate on the way to the commit (step 7, once —
§ Gate).

**Docs are not in that loop.** They come after the source freezes, at pipeline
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

**Both reviewers once beats one reviewer three times.** A lot review used to be a
single `oss-reviewer` pass, and its weakness was never the model — it was that
nothing argued against what came back, so a hallucinated guard and a real defect
arrived in one table wearing the same confidence. The cross-challenge in the
`full-review` skill is what separates them, and it earns more on a lot than a
second pass would: a lot's single pass is the only reading that code gets before
the next wave builds on it.

**The two cycles after the assembled review are conditional, not budgeted.** The
re-review rule below decides whether either is owed, and a tests-and-docs-only
fix spends neither — so the common shape is one review, not three. Three finished
reviews of the assembled diff stays the ceiling.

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
also what makes the retry rule below checkable: "say which model actually ran"
needs a declared model to differ from.

**A lot gets one review, and it is not a cycle.** When a lot's builder finishes,
and before that lot is merged, run `full-review` scoped to the lot — both
reviewers and the cross-challenge, one pass. `oss-reviewer` needs two things: the
worktree's **absolute path** and the lot's **base commit**. Both are needed — a
linked worktree shares the repo's refs, so `main...HEAD` inside one still spans
every wave merged before this lot, and a sub-agent inherits no working directory
of yours, so **every** path it resolves lands in the main repo until the path
anchors it — its file reads as much as its git commands. That is the lot's single
pass: fixes from it never buy it a second one. A run that died, was rate-limited
or fell back to another model is a **retry** here too, on the same reasoning as
the cap below — and a retry is not the review, so a lot whose review never
finishes does not merge.

**The integrator owns the findings, not the builder.** It challenges them against
the real code and fixes what survives, in the lot's worktree, before the merge —
§ Sub-agents already reserves "which findings survive" for the agent holding the
plan, and re-briefing a finished builder to fix its own review is the
self-classification that section refuses.

The assembled diff then enters the loop above, and **that is where the
three-cycle cap lives** — not per lot. It opens at full depth and on Opus, with
no door to come through. **A lot review is not a cheaper substitute for it**: a defect
in how two lots compose only exists once they are composed, and an integrator's
edit inside a lot's own files — a seam that had to move, a conflict that had to
be resolved — is reviewed there and nowhere else. What a lot review buys is the
next wave not building on code nobody has read, and a reviewer reading one lot
rather than five at once.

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

**A fix lands two inputs, not one.** The reviewer's reproducing input as a test
case that fails before the fix, **and one input that must remain allowed** — in
the same commit. The allow case is the half that matters: two more blocking
inputs never catch a fix that started refusing legitimate work, which is how a
guard ends up firing on its own documentation. If you cannot name the input that
must keep working, you do not yet know what the fix changed.

**Three cycles maximum, and only a finished review counts as a cycle.** A run
that died, hit a rate limit, or fell back to a different model is a **retry**,
not a cycle — a degraded reviewer returning nothing is indistinguishable from
convergence, and treating it as a cycle spends the cap on a review that never
happened. Say which model actually ran.

Stop earlier the moment a finished cycle produces no surviving finding. Say
which branch you took and why — "fixes were tests only, no re-review" is a
reportable decision, not a silent skip.

**Hitting the cap is never silent.** It writes a named residual into the PR's
`## Limitations`: which findings are unresolved, and what completeness was not
established. The cap is a budget, not evidence of correctness, and a change that
hits it with an unresolved finding on a security boundary does not land — it
goes to a human or to a redesign. `docs/decisions.md` carries the run where a
cap-out shipped silently and the residual was found the next day by an unrelated
review.

The stop is deliberate and it has a price: a false sentence in a comment or a doc
ships and lives until somebody reads it. Paying it down belongs upstream — the two
prose rules in § Conventions — not in extra cycles. `docs/decisions.md` carries the
run that showed why: three cycles, findings in prose only, each one an error the
previous cycle's own fix had introduced.

Every finding is a claim to verify, not an instruction to execute. Read the cited
code before accepting anything. Never accept a finding whose fix is to weaken a
test, delete an assertion, or soften a guard — that is the fix inverted.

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

`.codex/rules/default.rules` mirrors the allowlist in `.claude/settings.json`,
in two parts. Between `# skeleton:begin` and `# skeleton:end` sit the
skeleton's rules, the Codex form of the `Bash` entries the skeleton requires in
`settings.json`; the sync replaces that block, and refuses to when it would
drop a forbidden or prompt rule put inside it. Below the end marker sit the
project's own rules, which the sync never touches. **Keep the project's half in
step with its own `permissions.allow`** — a permission granted on one side and
not the other is a workflow that behaves differently depending on which agent
is driving, and that difference surfaces as a mystery stall. The CI lane's
grants are a different list: `.skeleton/project.json`'s `command_permissions`,
rendered into the lane's workflows only. A command there is allowed to local
Codex or Claude Code only once it is added to both files by hand, so a grant
given to the lane never widens what a local session auto-approves. `.codex/` may also carry agent,
command and skill definitions, but **no hooks**: Codex resolves those through its
plugin system, so a project-level `.codex/hooks.json` is silently inert.

### Plan challenge — automatic, every plan

**A plan does not reach the human until Codex has argued against it.** Before
`ExitPlanMode` (the Claude Code tool the gate hooks; on another agent, before you
hand the plan over):

```bash
.claude/bin/codex-run challenge "<challenge prompt + full plan text>"
```

**`challenge`, not `ask`.** The same invocation, and the gate accepts nothing
else. `ask` is also how § Codex refutes review findings and asks for a second
opinion, so a gate that took it would count any free-form Codex turn
as a plan challenge. It took anything at all until recently — the receipt carried
the mode and nothing read it, so a `codex-run review` finishing in the checkout
passed the plan gate (`docs/decisions.md`).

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

**Anything built in lots needs no door.** § Review cycle makes this the standing
shape there: one scoped run per lot at the lot's tier, then one on the assembled
diff on Opus, then at most two conditional cycles. The doors below are for a
change that was **not** built in lots, where the ordinary single-reviewer cycle
is still the default.

For that change it costs two reviews plus a challenge pass, so it is not the
default. **Three doors:**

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
| A change under `.github/`, `terraform/`, `.githooks/`, `.claude/hooks/`, or a migration directory `.github/agent-migrations` lists | any |
| The paths § Project lists under "Cannot get wrong" | any |

Tests, fixtures and docs do not count toward the counts: a large test file is not
a large risk, and counting it would make the threshold trip on exactly the diffs
§ Review cycle says to stop reviewing.

**Which tier the Claude side runs at is a separate question from whether this
skill runs at all** — § Reviewer tiers answers the first, the doors the second. A
`full-review` at Sonnet is still a full review: two reviewers and a
cross-challenge, which is the whole of what a door buys.

Below every trigger, the ordinary review cycle is the default — but door three is
open, and a small diff in the wrong place is exactly what it is for. What keeps
it honest is the naming, not a prohibition: "full review, door three — this is
the auth path" is a decision the human can overrule next time. "Full review"
with no reason given is the one to distrust.

## Hooks

Three layers, deliberately. **The lower a guard sits, the more clients it covers**
— which is why branch protection lives in Git and not in an agent hook, and why
an agent that is neither Claude Code nor Codex still cannot commit to `main`.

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

**Claude Code — `.claude/hooks/`**: `dangerous-actions-blocker.sh` on
PreToolUse `Bash|Edit|Write`, `block-secret-dump.py` on PreToolUse `Bash`, and
`plan-challenge-gate.sh` on PreToolUse `ExitPlanMode`. Registered in
`.claude/settings.json`, beside the `permissions.deny` rules that close `Read`
on the same credential paths. `docs/guards.md` has what each blocks, what fails
open, and the named gaps the suite asserts; `docs/secret-dump-guard.md` has the
secret-dump guard's.

**Three hooks, and that is the ceiling. Add one only if it blocks something or
decides something.** A hook runs a subprocess on every matching tool call, so one
that only prints is a tax on every call. The third earned its place by that
test: `block-secret-dump.py` refuses a command that could print a credential
file, because whatever a command prints lands in the transcript. Two were
removed for failing it:
a nudge that docs precede review, and a formatter resolving `prettier` and
friends from `PATH` — a globally-installed formatter disagreeing with the version
a project pins is diff churn. Formatting belongs in `make lint` or
`.githooks/pre-commit`, where the pinned tool runs.

**A guard that fires on prose fires hardest on whoever is documenting the rule,
and what it teaches is rewording rather than compliance.** That is why the Bash
checks are tokenised: each reads the **command word and its operands**, so a
pattern quoted in a message or a heredoc is not a match, and `rm -rf /tmp/x` is
not `rm -rf /`.

**The guard's completeness target is what the allowlist auto-approves, and
nothing more.** That bound is the difference between a finite job and an endless
one: "every way git can execute something" failed three review cycles in a row,
while "every way an auto-approved command can execute something" is a list you
can finish, because you wrote the allowlist. Read each rule by how it ends — a
`:*` or ` *` rule is a prefix at a word boundary, a rule with no wildcard an
exact match, and none of them substrings — and remember the matcher strips
wrappers before matching; `docs/guards.md` has both, with the measurement.
Anything outside the target prompts a human, which is where an irreducibly
dangerous command belongs. **Say
so rather than growing the guard**: a guard that claims a surface it does not
cover is worse than one with a stated bound.

**Widen the write boundary with `ALLOWED_PATHS` in `.claude/settings.json`**,
not by editing the script.

**Codex — none.** § Codex says why, and `docs/codex.md` § Permissions has the detail.

## Autonomous agent

One labelled issue becomes one pull request, opened in CI, never merged. The
mechanism is `.github/workflows/agent-implement.yml`; the operational detail —
bootstrap, which job holds which credential, the implementers, epic mode,
review before publish, caps, the rotation across up to four subscription token
slots — is `docs/agent-loop.md`. This section is the contract.

**`agent:go` is the only authorisation to write code.** The workflow requires
three things together: the label, `issue.user.type == 'User'` so a bot-authored
issue must be re-authored by a human to run, and `sender.type == 'User'` so an
automation with `issues: write` cannot apply the label on a human's issue. That is what stops
repository content — a fixture, a vendored doc, a merged outside contribution —
being laundered into an issue body and executed.

**Everything is decided before any model runs.** A first job, `route`, runs no
model and no project code: it reads the labels, the credentials, the review
loop's bounds, the epic plan, the issue contract and the lane's readiness,
chooses the implementer's model — the review model for an issue owing a RED
run, the dev model otherwise (`docs/agent-loop.md` § Which model runs where) —
and only then picks the token slot.
Every refusal there is reported on the issue as costing no model time.

**Nothing is published before it is reviewed, refereed and gated.** A
finished run's patch is reviewed in parallel by the review model and by an
OpenRouter model of another family, which also refutes the first's findings; a
referee on the review model checks every finding against the code and fixes
what survives; a script, never the referee, decides from the diff whether
another cycle is owed, up to `AGENT_REVIEW_MAX_CYCLES`; and a job with no model
runs `gate.yml`'s commands on the exact tree and parent to be published. Only
then does `publish` push once and post one synthesis comment. **The pull
request opens ready only when all of that completed**; a failed step, a failed
gate or a finding left to a human opens it as a draft that says why
(`docs/agent-loop.md` § Review before publish).

**The lane pushes as a GitHub App of the project's own**, so its pull requests
get CI like a human's. A clone sets it up once — the `AGENT_APP_CLIENT_ID`
variable, the App installed, its key a secret of an `agent-lane` environment
that admits the default branch alone — and `route` refuses before any model
while the variable or the environment is missing (`docs/agent-loop.md` § The
GitHub App).

### An `agent:go` issue is a lot brief, plus its tests

The five fields are already step 2's: the goal, the files it owns, the files it
may read, the seams it must honour, and the tests it must land. Add:

- **`## Tests to land`, naming actual cases.** No section, or one with nothing
  under it, and the workflow stops and comments. It does not guess.
- **`## Reproduction`, exactly, when the change fixes a bug.** That heading with
  content under it owes a RED run: the bug reproduced as a failing test first,
  the run written to `.agent/red-run.txt` with its command and exit status. A
  heading that only resembles it (`## Repro`, `### Reproduction`, `## Steps to
  reproduce`), an empty section, or more than one such section is refused before
  any spend, since each would drop the RED run or read it two ways. The one
  exception is step 9's French block: its `### Reproduction`, mirroring an
  English `## Reproduction` that has content, is the translation, not a near
  miss (`docs/agent-loop.md` § The issue contract).

**An epic is built by the same label.** An issue with GitHub sub-issues, or
titled `epic:` with a `## Tasks` checklist of `#n` lines, builds every lot its
checklist names that is ready, in waves, as one pull request
(`docs/agent-loop.md` § Epic mode). Each lot is its own issue carrying the brief
above plus `### Owns`; the epic's body carries no `## Reproduction` — that
belongs in the lot it concerns. **An `agent:go` issue is one pull request; a
plan spanning several pull requests is an epic.** Every lot builds in one
shared checkout — the lane's one exception to step 2's worktree per lot,
because the CLI refused every git command issued after a `cd`
(`docs/agent-loop.md` § Epic mode says what it costs).

**In a lane pull request, only the lane's own lines close an issue**, and the
rules are in `docs/agent-loop.md` § Closing the issue: one issue's pull request
carries `Closes #<n>`; an epic's closes each lot whose owned paths the patch
touches — which proves scope, not completion — and closes the epic only when
nothing it lists is left open; every doubt writes `Refs` with its reason. A run
that did not finish closes nothing and opens as a draft (`docs/agent-loop.md`
§ Salvaging an unfinished run). **After any merge into the default branch**,
the lane's or a human's, `close-done-issues.yml` closes every issue a
closing-keyword list names, where GitHub closes only the first, and an epic
whose sub-issues and `## Tasks` issues are all closed as completed — it reads
only text GitHub reads, and a doubt leaves the issue open (`docs/agent-loop.md`
§ After the merge).

### What replaced the change classes

The lane once required exactly one class label — `coverage`, `refactor`, `fix`
— and each declared what the diff could contain. They are gone; one left on an
issue is ignored. What a class decided is now split by who can be trusted with
each part:

- **Whether a RED run is owed is the human's**, read off the body a human wrote
  and labelled — the `## Reproduction` heading above. Nothing the model writes
  switches it off.
- **The commit type is the model's**, written to `.agent/commit-type` as one of
  this repo's conventional-commit types. It opens the commit subject and grants
  nothing: no check is skipped and no path widened for any value, which is why a
  model-chosen word is safe to take.
- **What a class used to oblige is the reviewer's.** No one declares any more
  that production code is untouched, that test contents are unchanged, or that
  coverage rose, and nothing checks it. Nor does anything ask for the input that
  must remain allowed: a reviewer holding a fix to the two-input rule of
  § Review cycle asks for it.

**Only part of the contract is machine-checked, and the split is stated rather
than blurred**, because this file is copied unread into every project and a
sentence claiming an absent guarantee is the failure § Conventions names first.

| Enforced by the workflow | Left to the human reviewing the pull request |
| ------------------------ | -------------------------------------------- |
| a `## Tests to land` section with content — on the issue, or on each lot of an epic — checked **before** the model is invoked | that the tests named are the tests landed |
| a `## Reproduction` owes a RED run: its near misses, an empty one and a duplicate are refused before any spend, and so is one on an epic's body; the run is refused before the model when the implementer grants no test command (`AGENT_CAN_RUN_TESTS`), and after it when a model step that finished left the RED record empty — an unfinished one is published as a draft that says no RED run was held | that the RED run fails at the pre-fix commit, and whether the input that must remain allowed is there |
| `.agent/commit-type`, when present, is exactly one of the eight types — read before the reviews are paid for, and again in `publish` | that the type is the right one, and what the diff does to production code, test contents and coverage |
| a pull request opens ready only when review before publish completed — every step succeeded, the final gate passed on what is published, and no `must` or `should` is left unresolved, deferred, unverified, contested at the cap or to a human; whether another cycle is owed is read off the diff by `.github/agent-review-cycle` and the class map, never off the referee; provenance in every envelope, ledger and manifest is stamped by a step that runs no model | whether a referee's fix or refutation is right — a refuted `should` ends on the referee's word, and the reviewers are models; under `AGENT_REVIEW_MAX_CYCLES=0` the cycle-1 findings are reported and not acted on, and do not draft the pull request |
| a non-empty pull request body from a model step that finished; an unfinished one gets a fixed stand-in line | that the body carries both languages and the three sections |
| the write boundary below, and in a directory `.github/agent-migrations` lists, added migrations only; for an epic, every path owned by exactly one built lot, listed in `.github/agent-integrator-paths`, or claimed for one lot under the rules of `docs/agent-loop.md` § Epic mode | whether each lot is complete — the lane closes one whose owned paths the patch touches, however much of its brief that is |
| only the lane's own lines close an issue from a lane pull request's body: the model's closing keywords are neutralised in its text and in every field the lane quotes; the epic closes only when nothing it lists is open as the body is composed, or later through `close-done-issues.yml` once everything it lists is closed as completed | whether anything it lists was reopened before the merge, and every closing form GitHub accepts that the rewrite does not know |
| the push and the pull request are the App's, its token minted after every guard has passed, with contents and pull-requests write only; its key is a secret of the `agent-lane` environment, which only `publish` and resync name; resync pushes no merge whose `.github/` differs from the default branch's | that the App, its permissions and the environment are set up as `docs/agent-loop.md` § The GitHub App says |
| no Anthropic or OpenRouter key shape, verbatim, under `.agent/` or in the patch | anything encoded or split; what the model's grant exposes (`docs/agent-loop.md` § What the model may do) |
| every model-written body posted on the pull request is neutralised — no image fetched, no raw HTML, no mention that pings | what the text says |
| that the project gate is **filled in** (`make gate-ready`), the allowlist non-empty, and the implementer's and the review loop's toolchains configured — checked before the model, because `gate.yml` skips `make all` and reports success while the gate is not | that the gate, once it runs, is testing anything |
| the gate's **verdict** decides draft or ready, and nothing else: the final gate runs `gate.yml`'s commands before publish, and `final-verify` reads its verdict, and a failure opens a draft whose synthesis says **Gate failed** | **a green gate on a bot pull request is not evidence.** The agent writes the tests, and a test runner's configuration lives in the test root it is allowed to write — a three-line `conftest.py` makes a failing suite exit 0. This is true of any contributor's pull request, human or not; it is why review exists. Read the test and configuration files the diff adds |

The unenforced half needs the project's own path layout and coverage tooling,
neither of which a skeleton has. `docs/agent-loop.md` carries it as work not yet
built rather than as a guarantee.

### What a bot pull request carries

step 9 in full — English then French, the three mandatory sections — as the
prompt asks and nothing checks; for an issue owing one, the RED run with its
command and exit status; and one comment, the synthesis of review before
publish — which reviewer found what, and what became of it
(`docs/agent-loop.md` § The synthesis comment). The RED run is kept in the
`agent-patch` workflow **artefact** with 90-day retention. It is an artefact
rather than a log reference because a log link is not a record: retention policy
can be shortened org-wide, and an artefact is downloadable rather than something
to scroll. Every lane pull request opens with a block the lane composes, not the
model: its closing lines, and for an epic the lots not built with their reasons,
under a caution when the epic is only partly built.

A pull request is opened as a **draft** when the OpenCode implementer built it,
since that path has not run live, when the run did not finish, when review
before publish did not complete, and when `publish` built it on a default
branch no gate ran on — re-parented there because that branch changed a
workflow while the run was in flight, which the App token could not have
pushed otherwise, or because it gained a migration the patch's own number
collided with, the patch's migrations renumbered above it
(`docs/agent-loop.md` § The final gate, on the default branch being
published, and § Append-only migration directories). The draft is the human's
to promote with `gh pr ready` once they have read why.

**The gate runs twice, once before the pull request exists.** The final gate
runs `gate.yml`'s commands — its `make harness`, its `make all` once `make
gate-ready` says the gate is filled in, its action-pin check — on the exact
tree and parent `publish` will push, with no model and no write token on any
of its runners: a runner per unit, `make harness` or one target `make all`
runs, every one gating the same patch bytes on the same parent, and the pin
check on a runner nothing model-written reaches; `final-verify` passes only
when all of them did. The structural suite holds the commands equal to
`gate.yml`'s, and the toolchain is the same by construction: `.skeleton/render`
writes `project.json`'s `base` and `gate` profiles into every leg of the final
gate and `gate.yml`'s gate job alike, and schema v1 has no profile of the
final gate's own to drift from them. A failure there makes the
pull request a draft, not a refusal. Then `publish` opens the pull request with the App's
token, so `gate.yml`'s own `pull_request` run starts on it as on a human's, and
that run is the run of record — the one branch protection reads, on the merge
with the default branch as it then stands. `verify-ci` only watches it start,
and `report` says on the issue whether it did. Both runs execute model-written
code with no approval click and a read token they do not persist.
`agent-resync.yml` then keeps every open lane pull request merged with the
default branch, so the gate keeps testing it against what it would merge
into.

A run of record means something only where the gate exists, so **the lane
refuses to start until it does**. `gate.yml` skips `make all` and reports
SUCCESS while the Makefile still holds placeholders — deliberately, per § Gate — and a bot pull
request would then reach a reviewer carrying a green required check that ran no
test and no coverage, with nothing saying so. A human author knows their own
gate is unfilled; nobody is standing behind a bot pull request to know it. So
the workflow asks `make gate-ready` **after the checkout and before the model**,
and refuses with the first unfilled target, spending nothing. One consequence,
stated because it surprises: **this skeleton cannot run its own lane** — its gate
is placeholders by design, and a clone must fill them in first.

### Which pipeline steps a bot pull request skips

Named here in full, because a rule that says every plan is challenged while a
whole class of PRs is not is worse than a rule with a stated bound:

| Skipped | Why, and what replaces it |
| ------- | ------------------------- |
| step 1's Codex plan challenge | the issue is the plan — for an epic, the epic and its lot briefs — and a human wrote or promoted it |
| step 2's lot machinery, for an epic | the lots are built by sub-agents inside one run, on one runner, one credential, one time budget and one shared working tree, each reviewed once by a read-only Claude sub-agent with no cross-challenge. **The assembled diff is built in lots, so the standing `full-review` of it in § Review cycle applies before it merges**, driven by a human |
| step 3's fast loop | there is no author at a terminal; the referees run the tests their fixes touch, the final gate runs the gate's commands before the PR exists, and `gate.yml`'s `pull_request` run follows once it is open |
| step 4's review cycle, driven by the agent holding the plan | review before publish runs it in CI: two reviewers of two families and a cross-challenge in cycle 1, a referee on the review model that settles every finding, and the re-review rule of § Review cycle mechanised by `.github/agent-review-cycle` over the diff and the project's class map, within `AGENT_REVIEW_MAX_CYCLES` — at most three cycles, as here |
| step 7's single hand-written commit | the bot lands one machine-written commit, typed from `.agent/commit-type` (`feat` when absent); the message names the issue, the SHA of the body the workflow validated and handed to the model, and for an epic the SHA-256 of each lot's brief |
| The standing threshold in § full-review | a routine refactor trips it, and review before publish approximates `full-review` rather than equals it: cycles 2 and 3 are one model, the OpenRouter reviewer reads only what the script sends it, and no human referees the referee. **A bot PR over that threshold gets a `full-review` before it merges**, driven by a human; review before publish does not count as one, though its synthesis comment is where that review starts |

Nothing about § Land is skipped. **Merging is the human's**, and a bot PR is no
different from any other. The lane's `Closes` lines take effect only through
that merge, so reading them is part of deciding it.

### The write boundary

**The lane may write only what `.github/agent-allowed-paths` grants**, and that
file ships empty, so a fresh clone's agent can write nothing until the project
fills in its own source and test roots. On top of it sits a deny core the
allowlist cannot grant, whatever it says, in **two tiers**:

- **Root only, case-folded** — `Makefile` and its `GNUmakefile` and `makefile`
  shadows, `.maestro.yml`, the external publisher's config, plus
  `skeleton.mk` and `.skeleton/`, the other half of the same
  gate: the Makefile includes `skeleton.mk`, which holds `all` and the harness
  list, and the harness runs `.skeleton/`'s drift check — and
  `.skeleton/project.json` is what the lane's own workflows, their toolchain
  and their grants included, are rendered from. The gate is the root
  one; a nested `Makefile` is an ordinary build file, and refusing it at every
  depth would refuse legitimate work.
  Case-folded so `GNUMakefile`/`MAKEFILE` cannot shadow the real gate on a
  case-insensitive macOS or Windows clone either.
- **Every depth, case-folded** — `.gitattributes`, `AGENTS.md`,
  `AGENTS.override.md`, `CLAUDE.md`, `CLAUDE.local.md`, `.github/`,
  `.githooks/`, `.claude/`, `.codex/`, `.agents/`, and OpenCode's
  `opencode.json`, `opencode.jsonc` and `.opencode/`. These are refused
  everywhere because a nested copy **defeats** the root one rather than
  duplicating it, or outranks a sibling already on the list: git reads the
  nearest `.gitattributes` for a subtree, the agents.md convention reads the
  nearest instructions file, `AGENTS.override.md` and `CLAUDE.local.md` are
  read ahead of their sibling `AGENTS.md`/`CLAUDE.md` by the agents that load
  them, directory-scoped agent, skill and plugin definitions are read out of a
  nested `.claude/`, `.codex/` or `.agents/` (the last is Codex's own
  repo-scoped plugin marketplace path, a livelier payload than a scoped
  instruction file), and OpenCode reads the nearest config walking up to the git
  root, merges it over the policy the lane passes it, and runs `.opencode/`
  plugins at startup. Case-folded because those mechanisms are
  case-insensitive on a macOS or Windows clone, where `.GITATTRIBUTES` is the
  file git opens. The leading dot is still required, so an ordinary
  `src/claude/` package is untouched.

"Case-folded" in both tiers means **NFKC then Unicode casefold**, not ASCII
lowercasing — APFS folds `ſ` to `s` — and without `python3` the boundary refuses
every patch rather than fall back to ASCII (`docs/guards.md` § The fold).
**`.github/agent-denied-names` is the project's own list** on top of both tiers:
names refused at any depth — nested `eslint.config.*`, `vite.config.*`,
`vitest.config.*`, `go.mod`, `go.work`, `.gitignore`, `node_modules` as shipped
— edited by a human, fail-closed if missing or malformed (`docs/agent-loop.md`
§ The write boundary, and why the patch is never applied to the worktree).

**Every guard is read from the commit the patch is built on** — the default
branch as `publish` fetched it, whenever the patch applies there — never from
the event's checkout, so a policy tightened on the default branch while the
model ran is the one the patch must pass. The default branch must therefore
carry the boundary, its two lists, the migration check and its config, or every
publish refuses.

`.gitattributes` is the tier-two entry with a demonstrated escape, and the
reason the tier exists at all: `* -diff` in `src/.gitattributes` renders every
file under `src/` as `Binary files differ` in the pull request, and
`* linguist-generated=true` collapses the subtree. A lane that leaves half its
contract to the human reading that diff cannot let the diff be hidden — and an
exact-name deny core protected only the root copy.

An allowlist rather than a list of protected paths, because the first version
was a denylist and three escapes were demonstrated against it: a rename moved
the CI gate out of `.github/` and showed only its destination, a non-ASCII
filename was quoted past the prefix match, and `.claude/bin/docs-check` was
writable while `make harness` executes it. A denylist has to stay complete for
ever; an allowlist refuses what nobody thought of.

`.github/agent-write-boundary` is the guard and its own suite tests the
behaviour — **every deny-core entry against an allowlist that grants it**, which
is the only form of that test that can fail; run under an allowlist that does
not grant them, all seven entries the deny core then held passed on a boundary
whose deny core had been deleted.
It also tests the paths that must remain **allowed** — a boundary
that refuses legitimate work is how the lane ends up unused rather than safe.

`.github/workflows/agent-workflows.test.sh` asserts the invariants that would
otherwise break silently, and `make harness` runs it. Its assertions are
structural rather than textual: credentials are computed per job across
workflow, job and step scope, and checked for **identity** rather than presence;
the label and author guards are resolved on the specific job that carries a
credential; step **order** is checked, and so is what may touch the index after
the boundary has read it. An earlier version was presence-of-string checks and
reported 28/28 on six workflows that each broke an invariant it claimed to hold
— one of them holding the model credential in the job that can push.

**What the write job may do is an allowlist, not a list of routes somebody
remembered**. Its `run:` blocks are read as commands, not as text: lexed, split
on the shell operators, and the **command word** of each segment allowlisted —
plus the actions it may use, the `git` subcommands `GIT_ALLOWED` names, the
`gh` ones `GH_ALLOWED` names, no container, no service, and no shell this suite
cannot read. `contents: write` grants the
Contents API, the merges API, tags, releases and GraphQL, so enumerating the
dangerous ones is the completeness problem the write boundary itself refuses to
take on.

Enumerating wrappers was tried first and is what the command word replaced. It
closed `env`, `sh -c` and `xargs`, and `G=git; $G push origin
HEAD:refs/heads/main` walked through; testing every token rather than the
command word then refused `echo Built from the verified tree in record time` for
containing the word `time`. One allowlist fixes both, and lexing normalises
`g"h"` to `gh` for free.

**One parse feeds every check in that section**, which is a rule about the suite
and not about the workflow. Three checks once used three readers — the command
allowlist a lexer, the push rules a second raw lex, the index ordering a regex —
and each weaker reader had a hole the strongest did not: `echo $(git push origin
HEAD:refs/heads/main)` was an `echo` to one and an allowlisted `git` to another,
and `git -c core.fileMode=false apply --cached` slipped a regex needing the two
words adjacent. Two readers of one line that disagree are a hole on their own,
whatever either misses separately.

The `git` subcommand allowlist is what makes the ordering check finite rather
than hopeful: of the subcommands it allows, only `apply` and `read-tree` write an index,
so "every index write precedes the boundary read" is a claim over a closed set.
Before it, `git send-pack` with a resolved URL reached the default branch
(the nickname form does not — it is plumbing) and `git rm --cached -r
.github` deleted the CI gate from the verified tree, both scoring a clean run.

## Keeping this file current

Update `AGENTS.md` whenever a change affects how agents work with the project —
new env vars, new commands, new structure, changed conventions. Rewrite the
affected section as a clean whole; docs land in the same commit as the code.
Reference detail belongs in `docs/*`; conventions belong here.

**In a project, that means § Project.** This block is the skeleton's, and a
change to it is made in oss-skeleton and arrives through `.skeleton/sync` — an
edit here is reverted by the next sync and fails `make harness` until then.

<!-- skeleton:end -->

