# Pipeline — reference

The rules are in `AGENTS.md` § Setup (the code index), § LLM Docs, § Pipeline, § Gate, § TDD,
§ Conventions, § Sub-agents, § Model routing and § Review cycle. This is what sits behind them: why each rule
has its shape, the measured figures, and the full gate target table. The
headings below mirror those sections, so a rule and its reason are found under
the same name. The procedure of steps 7 to 10 is the `land` skill
(`.claude/skills/land/SKILL.md`), and what `AGENTS.md` keeps of steps 0 to 6 is one line
each, with the detail under the same step's heading here.

## The code index

`AGENTS.md` § Setup installs CodeGraph with two commands.

Two separate steps, and the first indexes nothing: `install` only writes agent
config, `init` builds the graph. A file watcher keeps it current only under an
MCP server serving that path. Anything else queried from the command line — a
worktree above all — is as fresh as
its last `codegraph sync <path>`, and `codegraph status` does not say when it is
stale: `docs/lots.md` § The code index has the measurement, and the
`.claude/bin/lot` verbs that build and refresh a worktree's index.

## LLM Docs

**Fetch and read the relevant URL before working with that library.** Your memory
of a library's API is unreliable and silently out of date; the `llms.txt` costs
one fetch and settles it.

The skeleton's own: Claude Code, https://code.claude.com/docs/llms.txt (CLI,
agents, hooks, MCP).

## 0. Research & reuse

**Read the library's own docs** (`AGENTS.md` § LLM Docs) for the version this repo pins, not from
memory: confirm behavior via Context7 or the vendor's primary docs. **Scan for an existing
implementation** with `gh search repos`, `gh search code` and the package registry `AGENTS.md`
§ Project names. Prefer adopting or porting a proven approach over net-new code, and say what you
found and why you did or did not use it.

## 1. Spec

The audit is not the challenge: the
challenge attacks the design, the audit checks the plan covers every ask, file,
seam and unhappy path.

A change that skips the issue loses nothing: the three mandatory
sections of step 9 already carry what the issue would have held.

**Opening the issue.** Open one when the work will span more than one PR, when the plan carries
decisions or rejected objections worth reading later, or when it changes a convention, a public
interface or infrastructure, decided at plan time, before a diff exists. Otherwise skip it and say
so in the PR. Create it with `gh issue create --title "<what is being built>" --body-file <file>`:
`--body-file`, never inline `--body`, and the body opens with the issue's French recap, then its
detail in English (`.claude/skills/land/SKILL.md` § The recap).

**The issue body carries an ordered task checklist.**

```markdown
## Tasks
- [ ] <one commit or one PR of work>
- [ ] <the next one, in the order they must happen>
```
 GitHub renders `- [ ]` and
counts it, so progress is visible on the issue itself without a status comment
nobody writes.

The checklist's three rules are what stop it becoming ceremony:

- **A task is the size of a commit or a PR**, never the size of a thought. If a task cannot be
  finished and merged on its own, it is a heading, not a task.
- **Tick it when it is merged.** A
  checklist ticked at write time tracks intent, and intent is the one thing
  nobody needed recording.

- **Do not decompose a small feature.** A change that did not warrant an issue does not warrant a
  checklist; twelve tasks on a two-hour change is the failure mode this borrows *from*, not the
  reason to borrow it.

Reorder or add tasks as the work teaches you things. Do not delete one that turned out
unnecessary — strike it (`- [x] ~~…~~ not needed: <why>`), because the thing you decided against is
the part a reader six months out cannot reconstruct.

**Write the plan so several builders can run at once.** A plan that reads as
one sequence gets built as one sequence, whatever the tooling underneath would
have allowed.

- **The seams are decided in the plan.** Lots left to invent their own
  seams do not compose, and integration is where you find that out.
- **The shared registry files stay the integrator's.** Keeping all of these the integrator's is what stops "they both touch
  one file" collapsing a whole feature into a single lot: overlap on a
  registry is not architectural dependence.
- **Lots run in waves.** A wave ends at its slowest lot, so
  the lot after the slowest one is free and widening past it is not.

**Neither plans nor specs are ever committed to this repo.** The plan file is scratch, outside the
tree (`~/.claude/plans/…`): a committed plan rots the moment the code diverges from it, silently,
because nothing type-checks a plan. The issue is the durable record, and it carries the discussion
and a number the PRs point at. The body carries the agreed plan **and the objections you rejected
(Codex's, when it ran), with why** — the most useful thing in the issue six months later, and the
first thing a plan file loses. If the plan changes materially after sign-off, comment on the issue
rather than editing it into agreement with what you ended up doing.

## 2. Build

**If the build starts well after the plan did, re-fetch and diff the default branch first.** A
sibling pull request can land the same fix, or move a seam the plan relies on, in the meantime, and
a plan built against a stale tree spends the build rediscovering it.

## 3. Verify locally

Run the individual targets you are touching — `make test`, `make lint`, `make types` — to fail
before spending a review pass on code that does not build. **Not `make all`**: it runs once, just
before the pull request is marked ready (§ Gate). **Assume CI gates nothing until you have read the workflow files and confirmed
otherwise** — jobs gated on a label, on a branch, or on a path filter do not run on your PR, and a
suite that exists is not a suite that ran. `AGENTS.md` § Project records what CI gates here; state
what actually gates this change.

## 4. Review and fix the source

Writing docs before the review means every surviving finding invalidates a
paragraph. That is
the prose treadmill the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md) records, and its cause is the order of
these two steps, not the reviewer.

## 5. Freeze the source

Nothing below step 5 changes behaviour; if something does, the source was not frozen, and the work
goes back to step 4.

## 6. Update docs

Rewrite the affected section as a clean whole — no dated changelog, no "as of today" notes.
Conventions go in `AGENTS.md`, reference and history in `docs/*` (`AGENTS.md` § Docs map), in the
same commit as the code. Docs get **one pass and no review cycle of their own**, and `make harness`
runs `docs-check` to earn that: every `§` pointer resolves to a heading that exists, every
referenced `docs/*.md` exists, every documented self-test script exists, and `AGENTS.md` stays
under its byte budget. A dangling pointer fails CI.

**What no script checks is whether a sentence is true**, and that is the failure this repo suffers
from most. It stays yours: a quoted figure carries the command that produced it, and a "because X"
is checked against X before it is written.

## 7 to 9. Commit, push, PR

The procedure is `.claude/skills/land/SKILL.md`; these are the reasons.

**The issue link goes in the PR body, never the commit message.** Commits describe a change, the PR
the work, the issue the plan, so a commit can be cherry-picked or reverted without a stale issue
number.

**`Closes` or `Refs`, and the task line**: the rules are in `.claude/skills/land/SKILL.md` § Linking the issue;
the reason is that a closed issue is the record later PRs hang off, and step 10 ticks from that line.

**The PR opens as a draft, and `land` marks it ready once.** Every
push of the review cycle and any fix goes to the draft, where a project
with `skip_draft_gate` runs none of the gate's jobs; marking it ready runs the gate once.
Just before, for a project that reads it, `gate-attest post` publishes the local verdict,
and only when a `local-gate run` on that very head recorded one
(`.claude/skills/land/SKILL.md` § Ready for review). Mark it ready
only after the draft-era run of the last push has appeared: a ready run that
starts first can be masked by a later draft-era one. The wait covers `gate.yml`
and every project workflow that triggers on `pull_request` or `pull_request_target`
and starts for every push to the pull request's base (`.github/scripts/pr-workflows`
lists them, and exits 2 when it cannot decide, which falls back to `gate.yml` alone).
Not covered, and said in the skill: a workflow with a `paths` or `paths-ignore`
filter or without `synchronize` in its `types`, and a `pull_request_target` workflow
the pull request itself adds, edits or deletes (GitHub runs the base branch's copy).

**The recap is for a human who reads no code**: it is what they decide on, so it never needs the
English to be understood. A project that sets `overrides.recap` to `off` writes none
(`docs/project-json.md` § The overrides block). What happens to a body in the old bilingual format is in
`.claude/skills/land/SKILL.md` § The recap.

**"None" is a valid answer in the three required sections, and it is written out**: an absent
heading is ambiguous between "nothing to say" and "forgot". The optional `## How to test` is the
claim a reviewer can re-run instead of taking on trust.

## 10. Land

**Never merge the PR. The human does, and only when they say so.** A green gate
and clean reviews make it *mergeable*, which is a different question from
whether it should merge now — and so is "finish up": only an explicit instruction to merge this PR
is one (the rule: `AGENTS.md` § 10. Land).

**A delivered plan leaves no open issue**, and a state change alone says only that the issue ended.
Hence the three things the `land` skill does to each issue a merge touched: its state, read against
what actually shipped (a `Closes` that should have been a `Refs` shuts a live plan with no warning),
its checklist, and a comment saying what landed, what the plan promised that was dropped or deferred
and why, and what is left. A merged PR then leaves the feature branch, and any `lot/*` branch and
worktree it spawned, behind: a stale worktree holds real credentials, and the next `make lot`
refuses a name that survived.

### After a deploy

The rule is `AGENTS.md` § 10. Land. A merge, a green PR or a
built image is not a deploy: wait for that deploy's own success status on the
environment the runbook names, and show it with the first request. Each
state-changing step (a migration, a reseed, a cache purge, a rollback) runs only
on the human's go for that step, unless the runbook field lists that environment
under `no go on:`. A step that does not say how to verify it, why running it
twice is safe and how to roll it back does not run; a failed check stops the run
and is reported. A step is a data operation against the deployed app. `none`, a
missing field or a placeholder means nothing runs, and a Terraform-managed
resource is never a step. The cleanup above does not wait for a deploy
(`.claude/skills/land/SKILL.md` § After a deploy).

### Deploy concurrency

`.claude/rules/skeleton-github.md` has a deploy workflow queue, never cancel. With
`cancel-in-progress: true`, a project merging faster than a deploy takes
cancels every deploy before it finishes, and nothing reaches the environment.

## Gate

Every gate target, in full:

| Step     | Command                        |
| -------- | ------------------------------ |
| Lint     | `make lint`                    |
| Types    | `make types`                   |
| Tests    | `make test`                    |
| Coverage | `make coverage`                |
| IaC      | `make iac` — `terraform fmt -check -recursive` only, and a missing terraform CLI fails it: a warning exits 0, so CI's job reports green over a check that never ran. `validate` needs `init`, which downloads providers, so it stays out of the gate (§ Infrastructure) |
| Harness  | `make harness` — the project check (`PROJECT_CHECK`: `.skeleton/sync --check`, the doc-link check, `docs-check`, `gate-partition` and the config checks) plus the suites a project appended to `HARNESS_SUITES`, filled in already; in the skeleton also its own test suites (`.skeleton/harness-suites.mk`, which no project receives: `docs/sync.md` § A harness suite reads no file the project owns), all at once through `.github/scripts/run-parallel`. In the skeleton only, two more suites of its own list run: `ruff-check` holds the Python the skeleton owns (`.py` files and python-shebang scripts, by the manifest) to ruff's default rules when `ruff` is on `PATH` or `HARNESS_RUFF` names one (CI and the `harness-linux` image install a pinned one, CI only where `.skeleton/harness-suites.mk` exists; a skip line when neither), and `pipefail-pipes` refuses to let the skeleton's pipefail shell scripts feed an early-exit reader (`grep -q`, `head`, `sed …q`, `awk … exit`) through a pipe, since the reader's early exit kills the writer with SIGPIPE and pipefail turns that into a failure that comes and goes with timing. A project runs neither. native, and the target CI's `harness` job runs |
| Harness under Linux | `make harness-linux` — `make harness` natively on a Linux host, and elsewhere in a digest-pinned `ubuntu:24.04` container: Docker whenever it is available, even with an empty `HARNESS_SUITES`; without it a project whose `HARNESS_SUITES` is empty and whose `harness` is the skeleton's own rule (`make -s harness-native-ok` exits 0) runs the project check natively and the script says so, and any other project gets a refusal |
| Doc links | `make check-docs` — every relative markdown link resolves, case-checked; anchors are not checked |
| Action pins | `make check-actions` — every action pinned to a commit SHA with a `# <tag>` comment, the tag resolved when `gh` is logged in and said when it is not |
| Setup    | `make doctor` — not part of the gate; see § Setup |
| Help     | `make help` — not part of the gate: lists every target with a `## target: description` comment, in `skeleton.mk` and the `Makefile` (and, in the skeleton, `.skeleton/self.mk`); the gate plumbing is left out on purpose |
| Flake check | `make flake-check SKELETON_FLAKE_BASE=<commit>` — not part of the gate: re-runs the tests added or changed since `SKELETON_FLAKE_BASE` `SKELETON_FLAKE_RUNS` times (1 to 10, default 3) through the project's `test-changed`; `make flake-ready` says whether `test-changed` is there and filled in. CI's `flake check` job runs it on pull requests (below) |
| Agents eval | `make agents-eval` — not part of the gate: behavioural eval of Claude Code and Codex on the critical rules; real model calls, so run by hand (`docs/agents-eval.md`) |
| Workflows | `make skeleton-render` — not part of the gate: regenerates `gate.yml` from `.skeleton/project.json` (`docs/sync.md` § Importing into an existing project); `make harness` fails while it differs from what it renders |
| **All**  | **`make all`** — the targets `PARALLEL` lists, in parallel: Lint, Types, Coverage, IaC and Harness under Linux as shipped |

`Tests` is absent from `make all` on purpose: `Coverage` runs the same suite with
the threshold attached, so listing both would run it twice.

**Two files, two owners.** The `Makefile` is the project's: `PARALLEL` and the step targets, each a
placeholder until filled in. It includes `skeleton.mk`, which is the skeleton's and holds the
machinery — `all`, `gate-ready`, `doctor`, `help`, `harness`, `harness-linux`, `skeleton-render`,
the `lot` targets (which refuse while the lots module is off) and the two repository checks — so a
sync updates it without touching a project command.

**`make all` runs the harness under Linux when Docker is available; `make harness` stays native.**
A suite can pass on a Mac and fail on CI's Ubuntu runner, so on a Mac
`harness-linux` runs the harness in the container whenever Docker works. Without
Docker it runs the project check natively only for a project with no suite of its
own (an empty `HARNESS_SUITES`, `harness` being the skeleton's own rule), saying so in
one line; a project that appended suites gets a refusal naming `make harness` — it
never falls back to the native run, which would report green over a check that
did not run (the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md)).

**A silent harness is not a hung one.** One `make harness-linux` on
2026-10-15 (Apple-silicon Mac, Docker) printed 92s for its slowest suite,
`bash .skeleton/sync.test.sh`, since split into the parts `bash .skeleton/sync*.test.sh`.
While the suites run, `run-parallel` prints a progress line to stderr every
`RUN_PARALLEL_PROGRESS` seconds (default 60, `0` for none). An interrupted
`make harness` keeps its logs and prints their directory, except off Linux,
where `harness-linux`'s container takes them with it.

`run-parallel` opens with one stderr line, `run-parallel: <n> commands, <cpus> cpu(s), cap <n|none>`, and takes an optional cap, `RUN_PARALLEL_JOBS` (a positive integer; absent, `0` or invalid means every command at once): never more than that many run together, the rest starting in the order given as running ones finish. `make harness` sets it to 8, wherever it runs, `harness-linux` included; `HARNESS_JOBS` overrides it (`make harness HARNESS_JOBS=4`; `0` for all at once) and `harness-linux` forwards it into the container. `make harness` also hands the suites of `HARNESS_SLOW_FIRST` to `run-parallel` first, so the longest start earliest; the set of suites never changes. `make all` runs its targets through `make -j`, not `run-parallel`, so the cap does not apply to it. Starting every suite at once on a 2-vCPU runner made each one crawl; `.skeleton/sync` also hashes with `sha256sum` when it exists, `shasum -a 256` otherwise, with the same stamps.

**`make all` runs once, just before a pull request is marked ready, and only
when `.github/scripts/local-gate check` says run.** That is the run of record: a
gate that passed before docs, review fixes or a rebase verified a tree that no
longer exists. A local run earns its minutes only where CI trusts it in place
of its own (`skip_when_attested`, below, or `release_tags.skip_pull_requests`, where it says run), so `check` says skip wherever that
switch is off (unless `gate.skip_make_all_job` is true, where it says run) — the default and this skeleton's own setting — and CI's run at
ready is then the first full feedback, by design. `local-gate run` takes one
of its clone's slots and its worktree's lock and refuses a tree it already
recorded: never again on a tree it already recorded, up to three at once in a
clone by default, one per worktree (`docs/project-json.md` §
Running the gate locally before ready). A default branch that moves after the
run is left to CI, never chased with a second run.

**`PARALLEL` is the project's whole say over `make all`.** It lists plain target names, at least
one, and never `all`: every target that reads it refuses anything else, naming the fix, and `make
doctor` reports an unusable one as a `✗` — every target but `gate-ready`, which answers only whether
a gate target, or one it reaches, is still a placeholder, read off make's own rule database (`make
-pq`, which runs no recipe). Put what the gate needs in `PARALLEL`, never in an extension of `all`
itself: `gate-ready` reads `PARALLEL`, so an extension runs unchecked for placeholders. Move a target
out of it the moment it contends for a real resource — a fixed port, a test database, a shared build
directory, a lockfile. **Two more words are refused**, naming
them: a phony word with no recipe and no prerequisites (a name left in `.PHONY` after its
target was deleted, or one with only a pattern rule behind it), and a word with no rule at all that names an
existing file or directory (make calls it up to date). A name with no rule and no such path is left to
make: it fails on it, unless a pattern rule or `.DEFAULT` can run it. One residual is not caught: a
non-phony word that has a recipe and names an existing file or directory is skipped as up to date, so
list it in `.PHONY` (the usual cause is a `test/`, `docs/` or `build/` directory). CI reads a `gate-ready` refusal as "unfilled, skip" (except on a tag under `release_tags`, where an unfilled gate fails the job), so a broken
`PARALLEL` is left to `make all`, and CI goes red on it, never green: `gate-ready` stays 0 on those
words as on any broken `PARALLEL`. A parallel failure reports every broken target
rather than stopping at the first; `brew install make && gmake all` gives
readable parallel output on a Mac.

**A fresh clone's `make all` is red on purpose**, only on its unfilled placeholders — `lint`,
`types`, `coverage`, `iac` — and a red run records nothing to attest. This skeleton leaves
`skip_when_attested` off, so `local-gate check` says skip here and CI's `make harness` job, when
the pull request is marked ready, is the gate; the native `make harness` is a diagnostic, never
the gate. `harness` and `harness-linux` need no filling in, so they
are green from the first copy — the second wherever Docker runs or the host is
Linux, and natively on any other host for a project with no suite of its own.

**The skeleton's own gate is declared in `.skeleton/self.mk`, in the skeleton only**: `skeleton.mk`
reads it when `.github/scripts/is-skeleton` answers yes off the origin remote, never off the file's
presence, and it sets `PARALLEL` to `harness-linux` with `override`, so the seeded `Makefile`'s
placeholders do not count there. A copy of the template, a project, a clone with no origin or no git
reads nothing and refuses its placeholders as above. The file is `skeleton-only` in the manifest:
never shipped, never locked.

**CI calls `make all` too** — the same target, never a re-listing of its steps.
`.github/workflows/gate.yml` runs `make harness`, `make all`, an `action
pins` job that fails on a tag comment that does not resolve to its SHA, and,
on pull requests, a `flake check` that is never required (below); under the
proof keys below it also renders a `gate decision` and a `tested tree` job,
never required either. The
`make all` job **skips itself while `make gate-ready` says the gate is
unfilled** (except on a tag under `release_tags`, where an unfilled gate fails the job), and says so in the job summary — a permanently red check is one
people learn to scroll past, the same failure as an unrun gate reported green —
so a project that fills its targets in starts being gated with no edit to the
workflow. Its toolchain is rendered
from `.skeleton/project.json`'s `base` and `gate` profiles.

**A pull request may cost less, when the project asks.** Two switches of
`.skeleton/project.json`'s `gate` block, both off by default:
`cancel_superseded_pr_runs` cancels a pull request's run when a newer push to
it lands, in a concurrency group no push to `main` ever shares, and
`skip_draft_gate` skips the `make all` job (each `gate-shard` leg), the
`make harness` job, `action pins` and the flake check together on a draft pull
request and runs them all when the draft is marked ready for review.
A third setting, `skip_paths`, empty by default, a list of anchored globs, skips that job's toolchain and
`make all` when every file a pull request into the default branch changes
matches one; a push, another base, a protected path (`.github/`, `.skeleton/`,
`.maestro.yml`, a make file), a path outside printable ASCII or anything its
decision step cannot prove runs the gate.
A fourth, `cache`, empty by default, restores toolchain caches (home cache
directories only, a closed key grammar) in that job on every run, and saves
them only on a run of `main` (a push to `main` and, with `skip_tested_tree`, its nightly run) after that job's run passed (with shards, each
leg's own, whatever the other legs do): a pull request's run reaches no save,
and one that edits `gate.yml` to save writes only its own merge ref
(`docs/project-json.md` § Restoring a toolchain cache in the gate).
Why each is safe for a required check: `docs/project-json.md` § Cheaper pull request
runs.

**CI trusts a proof, never a claim.** A job may skip only on a proof it reads
itself, never on a statement in a pull request or a commit message, and a proof
that is absent, unreadable or doubtful is the full run: a skipped job reads as
passing to a required check, so a skip needs positive evidence, an output of
exactly `true`. Five keys of the `gate` block do it, each off by default:

- `skip_tested_tree`: a push to the default branch whose tree a pull request
  run already tested in full skips the harness, `action pins` and, when that run
  ran it green, `make all`. A `gate decision` job reads the record and a `tested
  tree` job writes it, and neither is ever a required check. The nightly
  `schedule` is its catch-up: a full run once the skip is live, nothing while it
  is shadow (`docs/project-json.md` § Skipping a tree already tested on main);
- `skip_when_checked_by` and `skip_when_attested`, experimental: a pull request
  head already carrying a green check run of a named app, or the commit status
  `skeleton/local-gate` that `.github/scripts/gate-attest post` writes after a
  whole local `make all` passed on exactly that tree, skips `make harness` and
  `make all`. `make all` records the tree itself through `gate-attest begin` and
  `record`, and only when the whole gate ran: a command-line variable, `-i` or an
  overridden `PARALLEL` records nothing (`docs/project-json.md` § Trusting a gate already
  run on the head);
- `route_harness`: a change that touches no harness input runs the doc checks
  or nothing (`docs/project-json.md` § Routing the harness);
- `skip_make_all_job` and `skip_flake_check_job`, for jobs a project runs
  elsewhere or not at all (`docs/project-json.md` § Jobs a project does not run in CI).

A local attestation is not a CI run, and a Mac arm64 result is not CI's amd64
one: unless a CI run of the tree is on record, the push to the default branch
runs the gate.

**In CI the harness checks run once, in the `make harness` job.** The `make all`
job (each `gate-shard` leg too) sets `SKELETON_HARNESS_JOB=1`, and the
`harness` target, reached through `harness-linux` or named in `PARALLEL`, then
prints that it is handed off and runs nothing: the required `make harness` job
runs it for the same commit on the same runner label, so a project's PR no
longer pays for them twice. Only that exact value inside GitHub Actions
(`GITHUB_ACTIONS=true`, which no step can rewrite) hands it off, so a local or
Maestro `make all` still runs it. `workflows.test.sh` keeps the hand-off safe:
the `harness` job takes no `if`, `needs` or `continue-on-error`, and
`SKELETON_HARNESS_JOB` appears nowhere in `gate.yml` but the one hand-off step.
The price: in CI the checks run under the runner's own `python3`, never under
an interpreter the project's toolchain sets up, and a branch protection that
requires `make all` without `make harness` (against `docs/guards.md` § Branch
protection) gates no harness at all, and so does a Maestro merge queue whose
`merge.required_checks` lists `make all` or a `gate-shard` leg without `make
harness`, which `maestro-config-check` refuses (`docs/agent-loop.md`).

**A slow gate splits into shards.** Each shard is a
named list of `PARALLEL`'s targets, and `gate.yml` runs one matrix leg per
shard with `make gate-shard`. The
required check stays one: the `make all` job becomes the aggregator over the
legs and passes only when every leg did, so branch protection names the same
three jobs with or without shards. The shards must be an exact partition of `PARALLEL`'s literal
words — a target in none stops running, one in two runs twice — which `make harness` checks
(`.github/scripts/gate-partition`). A leg's targets reach `make gate-shard` through the environment
only (`SKELETON_GATE_TARGETS`), never as a command-line value, which it refuses.
A shard may name a toolchain `profile` of its own, which only its leg installs,
between `base` and `gate` (`docs/project-json.md` § A toolchain per shard).

**New or changed tests are re-run, on pull requests.** `gate.yml`'s `flake
check` job (`docs/standards.md` § TDD, `no-flaky-tests`) checks out the merge
commit GitHub tests with `fetch-depth: 2`, so `HEAD^1` is the pull request's
base, installs the gate's own toolchain, and runs `make flake-check
SKELETON_FLAKE_BASE=$(git rev-parse HEAD^1)`. That writes the paths added, modified or renamed
to since the base (`git diff --no-renames --diff-filter=AM -z`, so a rename
arrives as its new path and a deletion not at all) to a temporary NUL-delimited
manifest, and runs `make test-changed CHANGED_FILE=<manifest>` `SKELETON_FLAKE_RUNS`
times, failing on the first red run and naming it; an empty manifest passes
without calling `test-changed`. Neither `SKELETON_FLAKE_*` variable reaches
`test-changed`, by its `MAKEFLAGS` or its environment, so a project variable
of the same generic kind (a `BASE` of its own) keeps its value. The project's `test-changed` picks the test
files out of the manifest and runs them (the seeded `Makefile` shows pytest,
vitest and Go, whose test files map to their package directories). The job:

- runs on pull requests only (`if: github.event_name == 'pull_request'`), once
  whatever the shards, and is **never a required check**: a red flake check is
  a finding to act on, not a merge block, and branch protection names the same
  three required jobs as before;
- skips itself while `make -s flake-ready` refuses, saying why in the job
  summary, as the `make all` job does: a project synced before `test-changed`
  existed, or whose `test-changed` is still a placeholder, is never red for it,
  and `make doctor` prints a `·` line until it is filled in; a project that
  turned the tdd module off skips it too, `no-flaky-tests` not being its rule;
- holds no token, so a project whose toolchain has a `packages_token` step
  gets a flake check that always skips, its summary line saying "private
  packages need a token this job never holds", rather than one that fails its
  install on every pull request;
- is outside `make all`, and neither target is ever in `PARALLEL`: the gate
  already runs the suite once through `coverage`.

In the tags-only mode (`release_tags.skip_pull_requests`) the job is not rendered and the check is a **blocking** part of the gate that earns `skeleton/local-gate`: `local-gate run` and the on-demand run execute `make flake-check` first, and a red one records or posts nothing (`docs/release-tags.md` § Tags only, with a merge lock).

**`make all` does not live in a Git hook.** The hooks stay fast and mechanical;
the gate is a discipline the pipeline states. The oss-skeleton decision history (OSS-Ventures/oss-skeleton,
docs/decisions.md) has the reasoning behind this section's rules.

### TypeScript defaults for a new project

The `Makefile`'s `lint` and `types` hints name Oxlint and TypeScript 7's native
`tsc`. They are a new project's day-one choice, while they cost no migration.

- **The figures are not measured here.** They are Owen Gretzinger's (Boardy),
  "How I made our CI 20x faster": lint about 2 min with ESLint against 5 s with
  Oxlint, a cold typecheck on one server 70 s with `tsc` against 13 s with
  TypeScript 7. A project measures its own with `time make lint` and
  `time make types`, before and after.
- **TypeScript 7.0** (stable since July 2026:
  https://infoq.com/news/2026/08/typescript-7-released/,
  https://www.theregister.com/devops/speedier-type-checks-in-typescript-70-as-first-stable-go-release-ships/5268828)
  makes the Go compiler the default `tsc`, installed as `typescript@7`;
  `typescript@next` is the nightly channel (per InfoQ). 7.0 ships without a
  stable programmatic API, so typescript-eslint, which loads the `typescript`
  package's API, and the Vue, Svelte, Astro, MDX and Angular template tooling
  stay on TypeScript 6 until 7.1. A project that keeps ESLint beside
  `typescript@7` installs `@typescript/typescript6`, a `tsc6` binary that
  re-exports the 6.0 API through npm aliases, for them (InfoQ).
- **Oxlint 1.0** is stable since June 2025
  (https://voidzero.dev/posts/announcing-oxlint-1-stable). `@oxlint/migrate`
  converts an ESLint flat config; `eslint-plugin-oxlint` turns off ESLint's
  overlapping rules while both run; type-aware rules such as
  `no-floating-promises` need `--type-aware` and `oxlint-tsgolint`, labelled a preview in August 2025;
  the current page no longer labels it
  (https://oxc.rs/blog/2025-08-17-oxlint-type-aware).
- **ESLint stays where it also formats**: Oxfmt, the formatter, is in beta
  (https://oxc.rs/blog/2026-02-24-oxfmt-beta).
- **Existing projects are not migrated.** A sync shows the two changed comment
  lines as a hand diff (`docs/sync.md` § The bounds), with nothing to apply.
- **With the maestro module on**, a project that adopts Oxlint adds
  `.oxlintrc.json`, `.oxlintrc.jsonc`, `oxlint.config.ts` and
  `oxlint.config.mts`, and any other config name its Oxlint version discovers,
  to `.maestro.yml`'s `deny_paths`, beside the `eslint.config.*` names.

## TDD

- **Any behavioral change ships with a failing test first.** A fix with no failing test first is a guess.
- **Characterization tests.** Without it,
  nothing tells you what your change broke beyond the case you meant to change.
- **An end-to-end suite, if the project has one, runs outside `make all`, asserts
  against data it seeds itself (no literal dates), and must be green on the
  default branch.** An external orchestrator's QA step, or any reviewer, runs it
  against every change, and a suite already red there fails every change for
  nothing.
- **Integration tests seed their own rows and never borrow existing ones.** A
  test that depends on whatever the database already holds passes on one
  machine and fails on the next.
- Coverage is a floor, not a target. 80% of meaningless assertions is 0%.
- **Code and tests behave identically on arm64 and amd64.** Every runner in
  `gate.yml` is `ubuntu-latest`, amd64; an Apple-silicon Mac runs
  arm64, and so does `make harness-linux` there, since its container is
  native. A test green on one has not run on the other. Floating point is
  where they part: a compiler may fuse `x*y + z` into one FMA instruction on
  one architecture and not the other, and the last bits differ.

## Conventions

- **A comment never refers to the conversation that produced it.** What the
  code does is the code's to say; a comment that needs the session to make sense
  is noise once the session is gone.
- **Generated code is never hand-edited.** A
  hand edit is reverted by the next generation, silently.
- **Dead code is deleted, not commented out.** Git holds the old version.
- **A comment that restates a rule owned by a named constant or function points to
  it — it never paraphrases it.** `see IDENTITY_FACTORS` cannot be wrong and cannot
  drift; a paraphrase does both the moment that constant changes, silently, because
  nothing type-checks a sentence. This is what makes the docs-only stop in § Review
  cycle cheap: a pointer needs no reviewer.
- **A sentence asserting a measured fact is a claim.** Provenance, not proof — a command can be pasted without being run, and a
  figure so decorated carries more authority than a bare one — but it leaves a
  population somebody else can inspect and re-derive.
- **A count of this repo's own files, checks or cases does not go in prose.** It
  is the one figure class that rots with nobody touching the sentence: the file
  changes, the number does not, and the command quoted beside it is what a reader
  uses to disprove you. A doc claiming "306 cases" while the suite prints 318 is worse than
  a doc that never counted, because the first one spends the reader's trust.
- **A refactor changes no behaviour, and lands in its own commit; a commit is
  one logical change.** A structural change mixed into a behavioural one hides
  the behaviour change from the reviewer.

## Sub-agents

An agent with no sub-agent mechanism does every phase itself.

### What is not worth delegating

- **Git — commits, pushes, PRs.** The mechanics are three commands; the work is
  the *message*, and the message needs why-this-change, what-was-rejected, and
  what the review found. Handing that context to a sub-agent costs more than
  writing the message with it. Worse, an agent that commits is an agent that no
  longer knows what it landed. The Claude hook refuses the `--no-verify` spellings
  and the Git hooks refuse a commit or push on `main` (§ Hooks); no guard
  catches bulk staging, which only step 7's "explicit paths" holds, and nothing
  catches a hollow message.
- **Tests.** *Writing* them is the build — RED before GREEN — so they are already
  inside step 2 and cannot leave it. *Running* the gate is one command, and
  *debugging* a failure is reasoning-bound. What a sub-agent adds in between is a
  paraphrase of the gate output, and a paraphrase is exactly how "the gate
  passed" gets reported by someone who did not watch it pass — the failure
  § Gate names first.

Bulk mechanical git with no narrative (which of thirty PRs are green) has no claim in it, so it is
ordinary fan-out, on the model § The pick per task gives research.

**Any code-writing sub-agent works in its own worktree**, from an explicit base (`AGENTS.md` § 1.
Spec), and is merged back as a narrative-free commit on its own branch, folded by you into the
branch you are working on.

## Model routing

This section applies with the model-routing module on; off, each agent runs on the model it is given.

Fan-out is cheap by cost policy, not by a measured claim about what a dearer
model would return. Say which model you picked when it is not obvious. The picks under § The pick per task are the current instantiation, not the
rule; research fan-out passes the `Agent` tool `model: "haiku"` to find, list or quote, and
`model: "sonnet"` when its result feeds a decision.

### The pick per task

- Research and fan-out: **Haiku** to find or list, **Sonnet** to weigh.
- Plan: the `/specify` planner where the skill is installed; otherwise the main
  agent, on the most capable model.
- Build: **delegated**, a **Sonnet** sub-agent.

**The tiers** are capability tiers, not model names: fan-out goes to the
cheapest model that can do it (the build included), the plan and the judgement to the most capable one available, and
names date fast.

## Review cycle

**Both reviewers once beats one reviewer three times**: the cross-challenge is
what tells a hallucinated finding from a real defect, and a lot's single pass is
the only reading that code gets before the next wave builds on it
(the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md)).

**The integrator fixes what a review finds; the builder is not re-briefed to.**
A builder fixing its own findings is the self-classification the re-review rule
below refuses, one step earlier: it decides what its own work needed.

**Re-review only if the fixes touched real code.**

- Docs, comments, or a brand-new test file → **stop.** Nothing a reviewer reads
  has changed in a way that can hide a defect; a second pass there invents work.
- Any production source file, or any edit to a line of an existing test or
  fixture → one more cycle. New code is unreviewed code, and
  a fix is exactly where a regression gets introduced.

Read that off the shape of the diff, never off your own reading of your own fix.
The classic bad fix is a weakened assertion — production behaviour wearing a test
costume — and "weakened or merely adjusted?" is a judgement the fixer makes about
its own work. So it is not asked for: touching an existing test line buys the
pass whatever the intent, and only a wholly new test file is free.

**A fix lands two inputs, not one.** The allow case is the half that matters: two more blocking
inputs never catch a fix that started refusing legitimate work, which is how a
guard ends up firing on its own documentation.

**Hitting the cap is never silent.** The cap is a budget, not evidence of correctness, and a change that
hits it with an unresolved finding on a security boundary does not land — it
goes to a human or to a redesign. the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md) carries the run where a
cap-out shipped silently and the residual was found the next day by an unrelated
review.

The stop is deliberate, and its price — a false sentence in a comment or a doc
ships — is paid upstream, by the two prose rules in § Conventions, not by extra
cycles (the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md)).

### Reviewer tiers

**Front-end is a default, not a tier.** The Sonnet rows exist because a layout
defect is cheap to find late and an authorisation defect is not — not because
front-end code is simple.

**Name the tier in the report.** A review whose model is not stated cannot be
weighed, and the cheap tier is precisely the one a reader wants told about. It is
also what makes the retry rule (`docs/standards.md` § Three cycles at most) checkable: "say which model actually ran"
needs a declared model to differ from.

### full-review

- **Your judgement** — **Say which door you came through, and for this one say why, in one line.** A
  discretion that has to name its ground stays auditable; a silent one is a blank
  cheque, and the cost lands on the human either way.
