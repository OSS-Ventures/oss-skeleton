# The autonomous agent loop — Maestro

One `maestro:go` issue becomes one pull request, built and opened by Maestro
and merged by it only when the human gave `maestro:merge` too, as its `merge` block allows (`AGENTS.md` § Autonomous agent). Maestro is OSS Ventures' internal build service and is not public; the skeleton talks to it as a compatible external build service through its held config, the `maestro:go` and `maestro:merge` labels and the brief grammar; a project outside OSS Ventures leaves the `maestro` module off or points that contract at a compatible service of its own. Maestro holds each project's
config itself: a project has no `.maestro.yml`, the skeleton keeps the file only as a template (§ The held config and deleting a project's own `.maestro.yml`);
§ Working with Maestro is what the project sets and what Maestro does with it, and this doc is
what the skeleton reads from a project's file, where one still exists, and checks about it. The skeleton used to
ship its own CI lane for the `agent:go` label: § Upgrading a synced project
retires it, § What the retirement gave up lists what went with it.

## The contract a brief and a run are held to

`AGENTS.md` § Autonomous agent keeps the rules that change state (the labels are
the human's; a bot pull request is merged and reviewed by a human unless the human gave `maestro:merge` beside `maestro:go`); this section
is the rest of the contract, moved out of it.

**`maestro:go` is the human's authorisation of an issue body as it stands.**
Maestro freezes the body when the label lands, so `/specify` asks before applying
it and edits through `.github/scripts/issue-edit`, which refuses while a run
holds the issue.

### A `maestro:go` issue is a lot brief, plus its tests

The brief is the lot brief of `docs/lots.md` § The lot brief, and names its entry
points as `file:function`; as `/specify` writes them, it also carries:

- **`## Tests to land`, naming actual cases, on a behaviour lot or a bug-fix
  lot** (`AGENTS.md` § TDD). Maestro does not require the heading, so only a
  mechanical or docs-only lot may omit it, unless it changes untested code,
  which owes a characterization test.
- **A `Reproduction` heading, at `##` to `####` in any case, when the change
  fixes a bug**, which Maestro checks at admission (§ What Maestro refuses, drafts and waits on). That
  heading with content under it owes a RED run: the bug reproduced as a failing
  test first. A heading that only resembles it (`## Repro`, `## Steps to
  reproduce`), or a second one, is refused, and the refusal names the heading it
  found. Whether a RED run is owed is the
  human's: nothing the model writes switches it off.

**An epic is built by the same label.** An issue with GitHub sub-issues, or
titled `epic:` with a `## Tasks` checklist of `#n` lines, builds every ready lot
it names, in waves, as one pull request; each lot is its own issue carrying the
brief above plus `### Owns`, and the epic's body carries no Reproduction heading
(§ Epic mode). **One `maestro:go` issue is one pull request.** A plan spanning
several pull requests is several delivery units: standalone issues by default,
and an epic only when merging any of its lots alone would leave the default
branch invalid or behaviourally incomplete in a way that cannot be made inert, or
to group independent tasks whose grouped standalone issue would exceed the
per-step size ceiling; a dependency or a preferred order alone gives standalone
units. A lot of an epic may carry `## Reproduction`: the implement step is routed
per lot, from the lot's own issue (read in Maestro's code, not run end to end) (`docs/lots.md` § Delivery units).

**On a Maestro pull request the closing lines are Maestro's**, and after any
merge `close-done-issues.yml` closes what GitHub's own keywords miss
(§ Closing the issue).

### Before a bot pull request merges

- **Merging is the human's**, as for any pull request, unless the human gave
  `maestro:merge` beside `maestro:go`: Maestro then merges it itself, and a
  change to a `merge.human_paths` entry still waits for a human's approval of
  its head. An agent applies neither label without the human's explicit word
  for that issue. The pull request's `Closes` lines take effect only through
  that merge, so reading them is part of deciding it, and of deciding to give
  `maestro:merge`.
- **A green gate on a bot pull request is not evidence.** The agent writes the
  tests, and a test runner's configuration lives in the test root it may write
  — a three-line `conftest.py` makes a failing suite exit 0. Read the test and
  configuration files the diff adds.
- **The review a bot pull request gets before it merges** is `AGENTS.md` § Before a
  bot pull request merges, which varies with the project's modules; it is not
  restated here.

## `.maestro.yml` is the one source of the path lists

A project that still holds a `.maestro.yml` keeps each list once, in it, and
otherwise Maestro's held config is the one source; the checks hold the file to
what Maestro and the write boundary need, with no second copy to compare.

| Key | Read by |
| --- | ------- |
| `write_paths` | `.github/agent-write-boundary`, for `/specify` and `make spec-check`; `maestro-config-check` (non-empty, every glob valid); `make doctor` (empty is a `✗`); Maestro, which refuses an empty list |
| `deny_paths` | the boundary, unioned with its built-in core; `maestro-config-check`, which requires every core name in it; Maestro, which knows only this list |
| `epic.integrator_paths` | `.github/scripts/spec-audit`, read from `HEAD`; `maestro-config-check`; `make doctor` (empty is a `·`); Maestro |
| `add_only_paths` | `maestro-config-check`, which holds it to the directories `.github/agent-migrations` configures; Maestro |
| `publish_checks` | `maestro-config-check` (the renumber, then the check, in that order, at most four); Maestro, which runs them |
| `ui_paths` | `make doctor` (empty is a `·`); Maestro's mount check |
| `verify.test_paths` | `maestro-config-check`, schema rule (14): with `steps.verify`, both or neither, at least one of `gate` and `qa` not empty, each glob valid and, read as a path, left alone by the boundary (`write_paths` grants it, no core or `deny_paths` entry refuses it); Maestro's publisher, which checks every file the verify step writes |
| `merge.required_checks` | `maestro-config-check`, in queue mode: naming `make all` or a `gate-shard (<name>)` leg means naming `make harness` too, since in CI those jobs leave the harness checks to it (`docs/pipeline.md` § Gate); Maestro's queue, which lands only on these checks, matched by exact name |

`.github/scripts/maestro-config-check` runs in `make harness` when Maestro is on (a project with the module off does not receive it or its schema, and `features suites` drops its entry) and prints every
problem at once with its fix; its header lists the checks. It skips, with one
line, when there is no `.maestro.yml` or when `project` is still a `<…>`
placeholder: Maestro holds the config, so no file is the normal case, and an
unfilled template left by an earlier sync is not checked either. Maestro refuses unknown keys, so no key of the
skeleton's own can be added; the check reads an unknown key of a known block as an
advisory when it is more than two edits from the block's keys, and as a typo (a
failure) when closer, so a far one passes the harness while Maestro's own loader
stays the full check; the schema is Maestro's config schema, vendored as `.skeleton/maestro/schema.json`, which
the template follows.

The classification table in `.github/scripts/maestro-fixtures.test.sh` is the
map between every code Maestro declares in the vendored `codes.json` and
`spec-check`'s: each is `spec-check` (with its equivalent codes), `maestro-only`
(admission or run state, or a filed-text property `spec-check` deliberately leaves to Maestro) or `stricter`. A contract sync that adds a code fails
that suite until the code is classified, and the suite also fails a fixture
code `codes.json` does not declare, a code it marks `admission_only` that a
fixture shows, a declared code that is not `admission_only` and that no fixture shows, and a `codes.json` that is not
a list of `{code, admission_only}` entries, each with a `summary` (one line, at most 160 bytes, no trailing period, a known kind then `: ` and text), with distinct codes, and a verdict whose `maestro` stamp, when it carries one, is empty, not a string, or not a prefix of `SOURCE`'s commit (a verdict without a stamp passes). A `maestro-only` code's meaning is that `summary` in `codes.json`: its row states the classification, plus a reason where `spec-check` cannot see it, which a filed-text code always carries. The `stricter` rows are skeleton
policy, not drift: `owns_integrator_path`, `owns_only_integrator_paths` and
`owns_moved_to_integrator`, where `owns-registry` and `owns-integrator-dir` refuse any integrator path;
`reads_inferred_dependency`, where `reads-needs-blocked-by` refuses a Reads of what another lot creates
without Blocked by, which Maestro repairs into an ordering dependency; and
the `owner/repo#n` task in an epic's `## Tasks`, which Maestro ignores and
`spec-check` refuses as `tasks-unreadable`.

## The write boundary

**A run may write only what the project's `write_paths` grants** (its `.maestro.yml`
where it still holds one, otherwise Maestro's held config), and `deny_paths` wins
over it; the template's `write_paths` is unfilled, so a run can write nothing
until source and test roots are granted.

`.github/agent-write-boundary` answers one question: will Maestro refuse these
paths? `/specify` runs it over every lot's owned paths, and `make spec-check`
runs it over an issue already filed, before anyone labels it. It guards nothing
at publish time; Maestro enforces its own boundary on a run. Paths arrive
NUL-separated on stdin, and `--print` renders what it grants, refuses and its
core.

- **The lists are `.maestro.yml`'s**, matched by Maestro's rules: an entry with a
  slash is a root-anchored glob (`*`, `?` and `[…]` stay inside one segment, `**`
  spans zero or more), an entry without one is a name matched against every
  segment at any depth, folded as `docs/guards.md` § The fold says. `deny_paths`
  wins over `write_paths`.
- **A built-in core is unioned with `deny_paths`**, never replaced by it: the
  gate (`Makefile` and its shadows, `skeleton.mk`, `.skeleton/`), the publisher's
  own `.maestro.yml`, and the names that steer git, CI or an agent. A config that
  forgot an entry cannot widen what `/specify` calls agent-ready. Maestro's
  publisher knows only `deny_paths`, so `maestro-config-check` requires every
  core name there too; root-only core entries deny at every depth under
  Maestro, which denies more and is safe.
- **It fails closed**: an unreadable config, a malformed list or a missing
  PyYAML is exit 2, never a pass; exit 1 is a refusal.

## Append-only migration directories

A directory grant cannot say "new files only", and a migration that has run is
never edited. Three places cooperate:

- **`.github/agent-migrations`** (seeded, the project's) lists each directory with
  its `width`, `suffix` and optional checksum and append files; shipped as
  comments only, it configures nothing. Its header is the grammar.
- **`add_only_paths`** in `.maestro.yml` carries one `<dir>*<suffix>` glob per
  configured directory, each also inside `write_paths`; `maestro-config-check`
  holds it equal to `agent-migrations` and leaves the checksum and append files
  out, since those are appended to.
- **`publish_checks`** runs `.github/agent-migration-renumber --worktree`, then
  `.github/agent-migration-check ${MAESTRO_MERGE_BASE} ${MAESTRO_BASE_SHA}`, from
  the default branch's tree, so a candidate cannot edit its own check. The
  renumber moves the candidate's migrations above the default branch's when
  that is all that stands in the way; the check then holds a configured
  directory to added, next-numbered files, appended checksum lines and appended
  list entries, refusing anything else, a test included. Both are no-ops while
  nothing is configured, though the renumber exits 2 on missing or inconsistent
  refs whatever is configured. The scripts' headers have the exit codes. The
  check names each file it refuses, a modified one, the checksum file or the list
  included, with `::maestro-refused::<path>`, and never for a numbering fault.
  Maestro offers to drop a file on a human's `/maestro retry drop` only when
  every file named is an added one.

The bound: the number is checked against the default branch as it is when the
run publishes, so two runs that both publish before either merges can carry the
same number. With no file holds (§ No file holds) neither waits
for the other, and once one merges, what follows depends on whether the two
conflict as text:

- **A checksum or append file, or the same file name, makes them conflict.**
  GitHub reports the second pull request conflicting, and Maestro resyncs it.
  The resolve step's publish runs the renumber again, which refuses the stale
  number, so the resync fails unless the resolve agent renumbers the migration
  itself, as Maestro's resolve prompt tells it to: one above the highest on the
  base, its checksum line appended. A resync that fails is the human's:
  `/maestro resync`, or a renumber by hand.
- **Neither, so no checksum file and another slug, conflicts with nothing.**
  GitHub reports the pull request mergeable and no resync starts. Only a merge
  queue catches it, since its candidate runs the publish checks and a renumber
  there sends the pull request to a resync, or the human merging.

A line the pull request adds that cites the old number, a test or a doc, is
refused by the renumber in every case and left to the agent or a human.

## Epic mode

An epic is an issue with GitHub sub-issues, or one titled `epic:` with a
`## Tasks` checklist of `#n` lines; each lot is its own issue. With
`epic.enabled` true, Maestro builds the ready lots in waves as one pull request,
and builds an epic as a single issue otherwise; which lots, how it attributes
paths and what its integration step does are Maestro's to say; what a project meets of them is § What Maestro refuses, drafts and waits on. What
this repo enforces before an epic is labelled:

- **Every lot declares `### Owns`**, each entry inside the grammar
  `.github/agent-issue-brief` accepts (a literal file, or a directory ending in
  `/`), and no two lots own a common file; a lot's `Creates` entries are also in
  its Owns. `spec-audit` refuses a violation, and `/specify` runs it before the
  first lot is filed.
- **Integrator paths are never a lot's.** `epic.integrator_paths` lists the
  registry files two lots may both add to — a barrel export, a router table, a
  schema index. `spec-audit` refuses an Owns entry that is one, or sits inside
  an integrator directory; a lot names the line it needs and the integration
  step writes it. It reads the list from `HEAD`, so commit a change to it first.
  A list that is missing, or an entry Maestro's loader refuses, is exit 2
  naming the fix. A standalone issue, no epic's lot, is its own integrator:
  `spec-audit --standalone` still validates the list but refuses no entry for
  naming one, and `spec-check` passes the flag only when its epic route finds no
  epic and GitHub says the issue has no parent, or a closed one (an epic with a
  single open lot is still an epic, and a lot of an open epic checked by its own
  number is still a lot; a parent that cannot be read counts as one, with a
  `parent-unread` warning).
- **The epic's own body** carries a non-empty `## Completeness check` and a
  `## Tasks` list Maestro can read in full (`make spec-check`, below). It carries
  no Reproduction heading with content: Maestro refuses an epic whose body has
  one, since it belongs on the lot that fixes the bug.

## The held config and deleting a project's own `.maestro.yml`

`.maestro.yml` and its mirror `.skeleton/seeded/maestro.yml` are skeleton-only:
tracked in the skeleton as the template the checks and the config schema read,
never shipped to a project. Maestro holds a project's config, and a tool that
finds no `.maestro.yml` reads that as held by Maestro.

What a sync does to a project's copy, when no lock records it (every project's,
since the file was seeded): an unmodified copy (bytes equal to any version the
skeleton ever shipped at that path, an unfilled template, inert) is removed; an edited or filled copy is kept, and the sync prints
a `kept` line for it on every sync until the project deletes it. The old mirror
`.skeleton/seeded/maestro.yml` is removed from projects too, intended, only when
unchanged since the last sync: an edited mirror is kept by the lock walk's
"edited here" list. No
retirement-ledger entry is involved.

**Before a project deletes its own `.maestro.yml`** (in its own pull request, after
its sync), check, in this order:

- **The held version is active, and the held config is what is validated, not the
  stale file**, against the target repository: `gate.command` and `gate.env` (an
  exact `make all` with a narrowing env fails the check), the queue
  `required_checks`, the migration publish hooks and their order, `deny_paths`
  against the skeleton's built-in deny list, `merge.mode`, `merge.ready`, and
  `add_only_paths` against `.github/agent-migrations`.
- **No live run has a `config_version` of NULL, and no open pull request belongs to
  an unpinned published run**: `resync`, `qa` and `fix` re-read the file for those.
- **Project-owned readers of the file are fixed first**: a gate-contract test that
  reads it must keep its coverage, integration and engine assertions; readers in
  the other projects are audited before the file goes.

Tags-only queue compatibility depends on the project's `.skeleton/project.json`,
not on the file.

## Working with Maestro

What a project that uses Maestro sets, and what Maestro does with it. The
framing is the intro's: Maestro is OSS Ventures' internal build service and is not public; the skeleton talks to it as a compatible external build service through its held config, the `maestro:go` and `maestro:merge` labels and the brief grammar; a project outside OSS Ventures leaves the `maestro` module off or points that contract at a compatible service of its own.

### What the project owner sets

Bringing a repository onto Maestro's side is the procedure of Maestro's
operators and is kept outside this repository; this section covers what the
project owner does in the repository. Caps and concurrency are the project's
own, read from its `.maestro.yml` where it still holds one, otherwise from
Maestro's held config.

- **Maestro holds the config; a project with no `.maestro.yml` has nothing to fill in.**
  The skeleton no longer seeds the file and keeps `.maestro.yml` as a template
  only. For a project still holding a filled copy, at the repository root on the
  default branch, every `<…>` value of the template is a placeholder:
  - `project`: must match `^[a-z]([a-z0-9-]{0,17}[a-z0-9])?$` — lowercase
    letters, digits and dashes, starting with a letter, ending with a letter
    or a digit, at most 19 characters — and must not be `ubuntu`. Maestro's
    loader enforces it.
  - `repo`: `owner/name` on GitHub.
  - `image_family`: **exactly `maestro-sandbox-<project>`**, which Maestro's
    loader also enforces.
  - `claude_code_version`, `workdir`, the gate's `setup` and its machine.
  - The path lists (`write_paths`, `deny_paths`, `add_only_paths`),
    `publish_checks` and `epic`: § `.maestro.yml` is the one source of the path
    lists holds the lists, once.
  - `prompt_profile`: the template ships `generic`. Leave the key empty only
    for Maestro's default layout. A project still holding a filled copy keeps its own file.
- **Run `make doctor`.** Once `project` is filled in, it prints every
  problem the default run reports as a `✗` and fails on it (an empty
  `write_paths`, which Maestro refuses, and epics left off among them), and
  names an empty `epic.integrator_paths` or `ui_paths` with a `·` — the
  settings that load fine and stay silent until a run needs them.
- **Maestro's own loader stays the full check.** `make harness` and
  `make doctor` run `maestro-config-check` (§ `.maestro.yml` is the one source
  of the path lists). `how_to_test_path`, when set, is checked as a literal
  relative file, and `make doctor` says with a `·` line when that file, or the
  default `.github/agent-how-to-test`, is absent from the tree.
- **Create the `maestro:go` label.** It is the one authorisation to build an
  issue.
- **In the tags-only mode** (`docs/release-tags.md` (with the `release-tags` module on) § Tags only, with a merge
  lock), the installation Maestro posts through needs "Commit statuses: write"
  on the repository, granted by hand and accepted per installation; until then
  a status post gets a 403 (documented, not observed).

What the first runs taught, each a setting the project owner makes in
its `.maestro.yml` where it still holds one, otherwise Maestro's held config, or in the project:

- **`gate.setup` installs what a fresh clone lacks.** Maestro runs on a fresh
  clone of the repository, so `gate.setup` is all that stands between that
  clone and `make all`. It installs the project's dependencies: without them,
  every gate target fails for a reason unrelated to the change. It also runs
  `git config core.hooksPath .githooks`, the line `AGENTS.md` § Setup asks of
  every clone: Git ignores the repository's hooks until it is set, so any
  commit made in that clone would skip them.
- **The end-to-end suite Maestro's QA runs must be green on the default
  branch.** If it is red there, every front-end lot comes back failing QA for
  nothing. Run that suite in CI or nightly from the start, or keep a named
  quarantine list of the cases known to fail, and name both in `AGENTS.md`
  § Project.
- **Registry files go in `epic.integrator_paths`.** A file several lots each
  add a line to — a list of converted screens, an API specification, a docs
  index — belongs to no lot: Maestro attributes every path to one lot per epic
  run, and a second lot claiming it fails the whole change. Listed there, the
  lots name the line they need and the integration step writes it once per
  wave. The list is read at admission, so a change applies from the next epic
  label.
- **Feed QA its counts.** When `MAESTRO_OUTPUT` is set, have the browser
  suite's command write `{"htt":{"pass":N,"fail":N,"skip":N}}` to that file
  from the suite's own report, counting the human-test-tagged cases. Maestro
  then drafts a pull request whose QA skipped every one of them, rather than
  reading a skipped suite as green. Unset, write nothing. The file may also
  carry `htt.failed`, optional: the failing test names, each the HTT id when it
  has one and otherwise `file › describes › title` cut to its last 200
  characters, at most 200 entries, each name once. Maestro uses it to tell a
  base that was already red from one the change turned red.
- **Run the end-to-end suite on the default branch, off every critical path.**
  A workflow on push to the default branch, never a pull-request check and
  never a step the deploy waits on, with a concurrency group per ref that
  cancels in progress, so a burst of merges costs one run. A small script
  keeps one "end-to-end red on the default branch" issue open while it is
  red, commenting the commit and the failing cases, and closes it on green.
- **Shard slow test jobs by package, with one owner for the split.** One
  script lists each shard's packages, and a check run in CI fails when a
  package is in no shard or in two. A build cache keyed per shard on the
  sources speeds a pull request's later pushes; **never on a job that runs
  model-written code**, where a poisoned cache would outlive the run.

### What Maestro refuses, drafts and waits on

Read against the version of Maestro the project runs on; each line is a
behaviour, not a setting to copy:

- **Maestro merges only as its `merge` block says.** Today that is its queue:
  `merge.mode: queue`, landing on `merge.required_checks`. Only
  `merge.ready: on_consent` keeps a draft until `maestro:merge`: with the
  default, `now`, a clean run is marked ready at once and the queue lands it
  with no `maestro:merge`, so `.github/scripts/maestro-config-check` refuses a
  queue whose `merge.ready` is not `on_consent`, for the rule of `AGENTS.md`
  § Autonomous agent to hold. `merge.mode: direct`
  is in the contract of `.skeleton/maestro` (`schema.json`, the `merge-direct-*` fixtures). In it, `maestro:go` and `maestro:merge` given
  together merge the pull request through GitHub's merge API once its gate is
  green and `skeleton/local-gate` is on the final head. A project that sets
  neither a queue nor `direct` merges Maestro's pull request by hand. `merge.human_paths`
  still needs a human's approval. Which pull requests may land with no human
  review is decided in `AGENTS.md` § Autonomous agent.
- **`## Tests to land` is optional to Maestro**: it accepts an issue without
  one (the vendored fixture `issue/tests-to-land-missing`), and it refuses an
  epic body with a Reproduction heading (`##` to `####`, any case) that has
  content: it belongs on the lot that fixes the bug. The skeleton's own rule is
  § A `maestro:go` issue is a lot brief, plus its tests.
- **The body is frozen when `maestro:go` lands**, so an edit during the run is
  never read. `.github/scripts/issue-edit` is the `specify` module's tool, which
  ships whether or not `specify` is on, and `/specify` uses it where it is
  installed; it refuses while the issue, its parent or an epic listing it carries the label,
  and says how to proceed: wait for the run, or `/maestro stop`.
- **A running ticket is changed by cancel and relaunch, never by a follow-up
  issue**, and only once the human approves it. This is the **live run** case,
  and the branch is never touched while a run is live. The steps:
  1. `/maestro stop`, a comment on the issue the run belongs to (the epic, for
     a lot). The run ends `stopped` and its status comment then reads
     **Stopped** by `/maestro stop`; until the stop reaches the step in flight,
     about a heartbeat, it still reads **Running.** A stopped run waits up to
     7 days for `/maestro retry` and keeps its pull request open: a stop never
     closes it, and Maestro never resumes a stopped run on its own.
  2. Close the run's pull request unmerged, if it opened one. Maestro then takes
     `maestro:pr-open` off. While that pull request is open, putting
     `maestro:go` back is a `/maestro retry` of the old run, which never reads
     the edit. For a lot an epic's partial pull request leaves open (`Refs
     #<n>`), take `maestro:go` off the epic first, let that pull request be
     merged, then edit the lot and relabel the epic: closing it unmerged takes
     `maestro:go` off the epic and discards the lots it built. A lot the
     partial pull request built (`Closes #<n>`) follows the steps here.
  3. Take `maestro:go` off the issue (and the epic).
  4. Edit through `.github/scripts/issue-edit --relaunch <n> --body-file <f>`.
     It refuses while the label is on the issue, its parent or an epic listing
     it, while any of them carries `maestro:pr-open`, while the newest status
     comment on any of them reads **Running.**, and while an open pull request
     on a `maestro/` branch is theirs: its branch is `maestro/<project>-<n>-<attempt>` (the project is its `.maestro.yml`'s where it still holds one, otherwise Maestro's held config's), or
     the footer Maestro composes at the end of its body has a line that opens
     with `Closes`, `Fixes`, `Resolves` or `Refs` and the issue number (an epic's pull request says `Refs #<n>` for a lot it
     has not finished, and a sentence that only mentions the issue does not
     hold it); a stop that produced no pull request passes. It refuses a
     `--add-label maestro:go` in the same call: the relabel is the human's go.
     An ordinary edit (no `--relaunch`) is refused too while `maestro:pr-open`
     or such a pull request holds the issue or its epic, with a pointer to
     `--relaunch`: the label is gone but the body is still what that pull
     request builds.
  5. Re-audit (`make spec-check issue=<n>`), then put `maestro:go` back only on
     the human's go.
- **A finished run is not relaunched for a code finding.** A run is finished
  when the newest status comment on the issue the run belongs to (the epic, for
  a lot) reads neither **Running.** nor **Stopped**, no resync is running, and
  its pull request is open with `maestro:pr-open`; a stopped
  run is not finished, it waits up to 7 days for `/maestro retry`. A targeted
  review finding on the pull request's code is then fixed on the pull
  request's branch, by the reviewer or the integrator, under `AGENTS.md`
  § Review cycle, and the human merges it, unless the human gave `maestro:merge` too (`AGENTS.md` § Autonomous agent). Relaunch stays for a finding that
  changes the unit's scope or design, or a product decision. Two cautions: a
  human commit on the branch makes Maestro skip that pull request's resync, so
  conflicts with the default branch are the human's from then on; and never
  `/maestro retry` a pull request carrying a fix, because a retry publishes the
  same result again and whether it overwrites the fix is unverified. What the
  status comment reads during a resync is also unverified. "No resync is running"
  has no check an agent can make: when a resync may be running (a merge to the
  default branch just happened and Maestro has the pull request open), ask the
  human instead of pushing.
- **A lot of an open epic labelled on its own is refused**, with a comment
  pointing at the epic; `epic.allow_lone_lot: true` admits it.
- **`gate.ready`, optional**: one command run before the first step, on the
  gate's machine and with the gate's environment, without `gate.setup`. A
  failure ends the run `not_ready` with the end of its output, before anything
  is built, and a retry never reruns it. `make gate-ready` is the command this
  skeleton has for it: a gate still made of placeholders stops there.
  Maestro's parser refuses keys it does not know, so add it only once the
  Maestro the project runs on knows the key.
- **`steps.referee.handle`**, optional: the severities the referee settles,
  from `must`, `should` and `consider`; the rest are listed as deferred in the
  pull request's synthesis. Unset, the referee gets every finding.
- **`ui_paths`, optional**: when set, a pull request that adds a non-test UI
  file matching it that no other code imports opens as a draft, `unmounted`.
  File-based routing, `import.meta.glob` and a computed lazy import read as
  unmounted: leave such directories out of `ui_paths`. Empty, the check is off.
- **Command steps hold no Claude seat and no Claude token**: `gate`, `qa` and
  `gate.ready` run shell only, so nothing in them may call a model.
- **After the last wave, a path no lot owns is the epic's own**, so the final
  integration may write the docs and registry lines it owes. Before it, an
  unowned path is still refused.
- **A publish refusal waits for `/maestro retry`**, a comment on the issue:
  a path outside `write_paths`, a bad config or credential. The retry
  publishes the same result again, with no machine and no seat, so it lifts
  only what changed outside the work — `write_paths` widened on the default
  branch, a repaired config, a deployed fix. To change the scope, close the
  pull request and label the issue again. A refusal whose check named added
  integrator files (`::maestro-refused::<path>`) can be lifted by dropping them
  with `/maestro retry drop`.
- **Integration runs targeted checks only** — build, types and lint on what
  it touched, and the named tests — because the final gate runs `make all`
  once on the integrated head.

### No file holds

The template ships `merge.hold_files: false`, with `conflicts: resolve` and
`steps.resolve`. What Maestro does with them, as Maestro documents it:

- **No issue waits for files.** An issue whose `### Owns` covers a file an open
  Maestro pull request changes is admitted, and an epic's lot is not skipped as
  `lot_paths_held`. The publisher still records each pull request's files.
- **A conflict goes to the resync, which owns its resolution.** When a push to
  the default branch makes an open Maestro pull request conflict, Maestro
  resyncs it: the `resolve` step merges the change onto the new base, then the
  review, the gate and QA run again. Clean, it stays published; a red gate or QA
  leaves it a draft with that cause; a resolution that changed a file the pull
  request did not change leaves it a draft, `resolution_widened`; a resolution
  that fails ends the run `resync failed onto <base>`, which later pushes do not
  retry and `/maestro resync` does; a pull request carrying a human's commit is
  skipped untouched. Nothing promises that a resync succeeds.
- **The three keys go together.** Only `conflicts: resolve` starts a resync,
  and Maestro's loader refuses it without `steps.resolve`, and the reverse. A
  project that drops them sets `hold_files` back to `true` with them.
- **The key needs a Maestro that knows it.** The sandbox runner reads the base's
  config and refuses a key it does not know: on a Maestro older than the
  vendored schema, remove the `merge` block from the project's `.maestro.yml`
  where it still holds one (otherwise from Maestro's held config).

**Rolling it back is the human's call**, per project: set `hold_files` back to
`true` (or remove the line, the default) when, over the window, either rate is
over its limit.

| | Rate 1, failed resolutions | Rate 2, drafts after a resync |
| - | - | - |
| Counted | each `resolve` step of the project's runs | each published run of the project that a resync reopened |
| Failed | an attempt that did not end ok, or the run's latest resolution ending in a failed resync or a draft | the run ends with a draft cause |
| Limit | above 10% | above 5% |

- **The source**: the last 7 days of the project's runs, read by Maestro's
  operators, print each rate and its count beside it, flagged over its limit.
- **The window** is the last 7 days; **the denominator** is the count printed
  beside the rate: the resolve steps for rate 1, the resynced runs for rate 2.
- **Read the denominator with the flag.** Maestro flags at any count, so below
  20 in it a single failure can put a rate over its limit: the human reads the
  failed runs before deciding, and no flag goes unread. At 20 or more the flag is
  the signal. A low-volume project is never silenced by a floor.
- **The scope** is one project: rates are never pooled across projects.
- **What it cannot see**: only the latest outcome of a run counts, and a draft
  set before the resync and kept counts as a draft after it.

### Skipping CI on what Maestro's gate already passed

**Not available today: Maestro posts no `maestro/gate` check.** Its publisher
no longer has the route that posted it, and holds only read access to checks,
because a step's own code on the build machine could forge a green
one (reported by Maestro's own session from its code, and matched by a
project that found no such check run or status on Maestro pull
request heads; not observed from this repository). Until Maestro posts it
again, a project does not set `gate.skip_when_checked_by` for Maestro: a pull
request Maestro builds runs `make harness` and `make all` in CI when it is
marked ready, and the one proof left is the local attestation
(`gate.skip_when_attested`, `docs/project-json.md` § Trusting a gate already run on the
head). An `app_id` set anyway skips nothing: an absent check is no proof.

What the switch does, for the day the check returns or for another app that
posts one: Maestro's gate runs `make all` before it publishes, and
`gate.skip_when_checked_by` in `.skeleton/project.json` takes
`{"app_id": <the id of the app that posts the check>, "check": "maestro/gate"}`; a pull request
head carrying a green check run of that name from that app then skips
`make harness` and `make all`. The app id is the project's own to supply, from
its Maestro configuration: this repository does not know it, and
ships no value.

- **Experimental.** `gate-verdict` is unvalidated on real GitHub until a
  canary has seen each acceptance and refusal; no check-run case has
  been observed.
- **A red `maestro/gate` vetoes.** With `skip_when_attested` set too, a failed,
  pending or neutral Maestro check makes the verdict `gated=false` whatever a
  local attestation says; only an absent one falls through to it.
- **With `skip_tested_tree` set, the push skips the harness too.** A head the
  `maestro/gate` check proved is recorded (`gate-tested-<tree>-a0-app`), so the
  push that merges it skips the harness and `action pins` as well (`docs/project-json.md`
  § Skipping a tree already tested on main): the app's gate is then the only
  place the harness checks run before `main`, until the nightly run.
- **`make all` must be the command Maestro's gate runs.** `maestro-config-check`
  (in `make harness`) refuses `gate.skip_when_checked_by` when a filled
  `.maestro.yml` exists and its `gate.command` is not exactly `make all`, or its
  `gate.env` sets `MAKEFLAGS`, `GNUMAKEFLAGS`, `MFLAGS`, `MAKEFILES`, `PARALLEL`,
  `SKELETON_HARNESS_JOB` or `GITHUB_ACTIONS` (each changes what `make all` runs,
  and the last two make `make harness` hand off to a CI job this gate never
  runs), or `.skeleton/project.json` cannot be read. A Maestro gate running
  `make gate` covers neither `harness-linux` nor `iac`, which the skip would then
  leave running nowhere. **Not covered, residuals:** the check is not tied to
  Maestro (a project whose `.maestro.yml` is still the unfilled template, or an
  `app_id` that is not Maestro's, is not verified), `gate.setup` can shadow `make`
  or rewrite the Makefile, and any other `gate.env` variable a project's own
  targets read.
- **Only a change touching no harness input is trusted.** The verdict refuses a
  head whose change touches one (`.github/`, `.skeleton/`, `.claude/`, a make
  file, …), so a pull request editing the gate itself always runs it.

**Beside the tags-only mode** (`release_tags.skip_pull_requests`, `docs/release-tags.md` (with the `release-tags` module on)
§ Tags only, with a merge lock), `gate.yml` runs on no pull request, so the
renderer refuses `gate.skip_when_checked_by` beside the key, and
`maestro-config-check` refuses `merge.mode: queue`: the queue lands only on
check runs, by a merge commit no `skeleton/local-gate` status covers. `merge.mode: direct`
(with `maestro:go` and `maestro:merge` both given) is in this skeleton's
contract. What Maestro's session reported, deployed but not observed from
here: its publisher posts that status after its own gate, on a head it still
finds to be the pull request's. Until a project has seen Maestro post the status, a Maestro pull request
nobody pushed to merges by the administrator bypass; one a human pushed to
goes to the on-demand run (`docs/release-tags.md` (with the `release-tags` module on) § Tags only, with a merge
lock).

## Closing the issue

On a Maestro pull request the closing lines are Maestro's. GitHub closes only the
first issue of a `Closes #1, #2` list and never a parent when its sub-issues
close, so the `close-done-issues` workflow (`pipeline` module) finishes what the keywords
leave, on every merge into the default branch and every issue close. On a
Maestro pull request it is a second, idempotent closer; its value is a human
pull request's `Closes` list and an epic finished by hand.

**The workflow's `if` is a prefilter, so a run that cannot close anything bills
nothing.** An issue closed other than as `completed` starts no job (an epic needs
every sub-issue completed), and a merged pull request starts one only when its
body holds a `#` and one of `close`, `fix` and `resolve`, substrings of every verb
the closer accepts. Both are supersets of what the script acts on, and the suite
holds the two together. The superset proof is ASCII: `contains()` ignores case,
and Python's `IGNORECASE` also equates the dotless `ı` and long `ſ` forms that
GitHub's `contains()` may not, whose effect is the safe one, an issue left open.

### After the merge

the `agent-close-done-issues` script (`pipeline` module) does the work, holding the job token alone
(`issues: write`, `contents: read`; no model, secret or App):

- **It closes every issue a closing keyword names**, list and all, read from the
  merged pull request's body.
- **It closes an epic once everything it lists is done**: every sub-issue and
  every same-repository issue its `## Tasks` names, closed as completed, a
  pull request counting once merged. A lot closed as not planned, a pull request
  closed unmerged, or a Tasks line it cannot read as this repository's issue
  keeps the epic open: doubt closes nothing.
- **It reads only what GitHub reads**: code spans, HTML comments, indented lines
  and everything from the first fence on are dropped first, since a closer it
  misses leaves an issue open and one it misreads closes an issue nobody closed.
- **Its limits**: a merged pull request from a fork gets a read-only token, so
  the closes fail and the run goes red — close those by hand. A close made with
  the job token starts no further run, so nested epics do not cascade.

## Unattended runs

A run is unattended when no human is in the session to answer: a Maestro run, a
CI job, `claude -p`. **Unverified: which agent Maestro runs.** Nothing in
this doc or `.skeleton/maestro` says it; this section assumes it is
Claude Code in a clone of the project, which loads every skill an attended
session does. Nothing in the clone tells it nobody is there, so the rules say so
(`AGENTS.md` § Autonomous agent). That sentence applies wherever the run's prompt
says it is unattended; the repository has no such signal for `claude -p`, so
there it rests on whoever launches the run saying so.

- **The issue body answers only what it says.** `maestro:go` authorises that
  body as it stands; it is not a standing "just go" for a question the body
  leaves open. A step that waits for the human stops the run there, and the run
  says what it was waiting for in its last message.
- **Every skeleton-owned skill, the Codex adapters included, says what an
  unattended run does**: an `**Unattended run:**` line above its first section
  and the words "unattended run" in its description.
  - `artifact-port` is runnable unattended: the issue body answers § 1, and what
    it leaves open stops the port at § 1 with no component written (§ 0's pin
    stays).
  - `specify` and `skeleton-sync` are attended-only: the first questions the
    human one decision at a time and asks before labelling, the second needs
    the human's explicit consent before the sync. An unattended run never
    starts them.
  - `oss-audit` is attended-only: the human launches it and chooses the
    findings, and an unattended run never starts it.
  - `full-review` is scoped to Maestro: a Maestro run does not start it, since
    it has its own review and the human-driven pass, when one is owed, is the one
    § Before a bot pull request merges requires (none when the human gave both
    labels); a human or CI job that asks for it is Door 1
    and may run it.
  - `land` states its own behaviour: § 10 holds and it never merges; whether the
    runner or the skill pushes and opens the pull request is the runner's
    contract, followed from the issue's brief. The agent files wait on nothing.
- **A run does not enter plan mode.** What waits on a human is `ExitPlanMode`'s
  plan approval. `.claude/hooks/plan-challenge-gate.sh` (the codex module's
  file) denies it until a Codex challenge receipt exists; it fails open without
  `jq` or a project directory, and with a reminder when no `codex` is on its PATH,
  and an agent passes it by running `codex-run challenge` itself. Passing the gate does not supply the approval,
  so the issue body is the plan.
- **Unverified: where Maestro surfaces a run that stopped on a question.** The
  stop is in the run's last message and the pull request it opened, if any; this
  repository does not check that a human sees either.
- **A project's own skills cannot be annotated from here.** The skeleton ships
  and owns only its own; the `AGENTS.md` sentence, a step that waits for a human
  stops the run, is what covers the project's human-gated skills.
- **`docs-check` holds the skeleton's own skills to it**, by the manifest's list
  of owned files, so a project's own skills are never judged
  (`docs/instructions.md` § Who reads `AGENTS.md`, and why it stays lean).

## Looking at a filed issue

`make spec-check issue=<n>` runs the filing audit of the `specify` skill on an
issue already filed, before labelling it or after a hand edit; it is read-only.
An epic has every open lot it names audited in one `spec-audit` call, so cross-lot
overlap is seen (a closed lot is skipped, as Maestro skips it, though the epic's
structural checks still read every task); any other issue is audited alone, in standalone mode unless it has a parent issue, and the boundary
above is run over its owned paths. It also follows each audited lot's `### Blocked by` to the open
issues outside the audit (another epic's lot, a standalone issue), up to `BLOCKER_FETCH_LIMIT` of them, and refuses
a `blocked-by-cycle` that runs through them, which `spec-audit` cannot see; a blocker
it cannot read (`blocker-unread`), or the limit (`blockers-truncated`), is a warning only: the edge is unknown, so that cycle went unchecked. It reads `.maestro.yml` at `HEAD`, so run it
from the default branch as Maestro will build it, or pass `ref=<commit>` to read
another commit's tree and `.maestro.yml`. Every refusal line is `spec-check: #<n>:
<code>: <message>`, the codes being `CODES` in `.github/agent-issue-brief`, where
each carries a kind (mechanical, semantic, human, environment) the skill routes by;
a `warning <code>` line never changes the exit code. Exit 1 is a refusal, 2 an
environment fault. `.github/scripts/issue-edit` is the one way `/specify` edits
an issue: it refuses while a run holds it, since the body is frozen at the label.

### The project's spec checker

A project keeps its own rules about what a lot body must hold (say, that every
`## How to test` step, when a lot has one, parses) in one seeded, project-owned program,
`.skeleton/project-spec-check`. The skeleton ships a stub that checks nothing;
`.skeleton/` is denied to Maestro's runs, so a model cannot edit it. There is no
registry and no configured command line: the file is the whole configuration.

`spec-check` runs it once per open lot it audits (the single issue, or each open
lot of an epic; never a closed one, and none at all for an epic already refused
for `max-children`):

```
.skeleton/project-spec-check --issue <n> --ref <sha> [--epic <m>]     # body on stdin
```

`--epic <m>` is present exactly when the issue is audited as one of epic #m's
lots: each open lot of an epic checked by the epic's number, and a lot checked by
its own number whose parent, #m, is open. A lot of a closed epic is a single issue,
as Maestro builds it, with no `--epic`; one whose parent cannot be read is audited
as a lot but gets no `--epic` either, since there is no number to give, and
`spec-check` warns `parent-unread`. The contract:

- **It is read at the ref.** `git ls-tree` at the resolved commit decides: absent
  there means no check, whatever the working tree holds; present but not a regular
  `100755` blob (a symlink, a file without the executable bit) is
  `project-check-config`, exit 2.
- **It runs from the commit's own tree**: the tree is written once per run from the
  commit's raw blobs, so the checker and everything it reads are that commit's
  tracked files. No attributes, filters or line-ending conversion apply, from the
  ref or from the caller's git configuration. A symlink stays a symlink, an LFS
  file arrives as its pointer, never fetched, and a submodule as an empty
  directory. A tree it cannot write faithfully is `git-failed`, exit 2, never a lighter
  check: two paths a case- or normalisation-insensitive filesystem would merge, or a
  `git cat-file` answer that is not exactly the blob (a missing object, a short read, a
  non-zero exit). Each lot gets a fresh copy of it (a tracked symlink stays a
  symlink), so one lot cannot leave state for the next. An untracked dependency
  is absent there; commit it or vendor it.
- **It sees nothing but** `PATH` (the caller's), `LANG`, and a private `HOME` and
  `TMPDIR`: no `GH_TOKEN`, no other variable. It runs in its own process group
  under one 60 second deadline for the whole run, and the whole group is killed
  when the checker ends, however it ends, so a background child in the group does
  not survive. A process that left the session (`setsid`) is not killed: its
  pipes are read for 2 more seconds, then abandoned. Its stdout and stderr are
  bounded to the first 64 KiB each. `SPEC_CHECKER_TIMEOUT` can only shorten the
  timeout.
- **Exit 0** passes. **Exit 1** refuses as `project-check` (kind human) under the
  lot's number, carrying the first non-empty stderr line with escape sequences,
  control characters and bidi controls stripped, cut to 200 characters. **Exit 2,
  any other code, a signal, a timeout or a failure to start** is
  `project-check-failed` (environment, `spec-check` exit 2), never a pass.

- **The keyword is never narrowed.** A checker that enforces `how-to-test: required` from
  § Project's *Spec checker* field requires `## How to test`, or a `No reader-visible change: <reason>` line,
  of every lot that changes behaviour, never narrowed by path or by reader-visible surface.

**This is trusted project code consuming untrusted issue text.** The body arrives
on stdin only, never in an argument, so read it there and never put it in a
command line, an `eval` or a filename. The isolation above limits what a mistake
costs; it is not a sandbox, and the checker still has the network and the
extracted tree.

`spec-check --doctor` validates the checker at `HEAD` through the same resolver
and is what `make doctor` runs: a `·` line when a valid one is committed, a `✗`
line on a config problem, nothing when there is none. `/specify` takes what the
checker enforces from § Project's *Spec checker* field and passes it to the
planner, so lot bodies are written to pass it.

## Upgrading a synced project

A project on the skeleton's earlier lane runs the sync from a skeleton checkout,
on a clean tree (`docs/sync.md` § Retiring a file the skeleton used to ship);
the lane's group is `agent-lane`.

1. **Port the lane's lists into Maestro's held config (or the project's own `.maestro.yml`, where it still holds one) before deleting them.** If the
   project filled `.github/agent-allowed-paths`, `agent-denied-names` or
   `agent-integrator-paths`, copy them into `write_paths`, `deny_paths` (the
   boundary's core is already required there) and `epic.integrator_paths`.
   `make doctor` prints a `✗` for an allowed-paths or integrator-paths list that
   still holds entries while no filled `.maestro.yml` exists (Maestro's held config is
   not read from the repository, so port it there), and a `·` once one is filled. No conversion is automatic.
   **1b. Edit a v1 `.skeleton/project.json` by hand** (`docs/project-json.md` §
   Earlier schemas, refused) before any sync. The sync names the retired groups
   first, so a plain sync does not mention the file; `sync --retire agent-lane .`
   then refuses a v1 file, writing nothing, until the edit is made.
2. **`../oss-skeleton/.skeleton/sync .`** refuses, writing nothing, while the
   project holds a retired path, and prints the flag it wants.
   **`… sync --retire agent-lane .`** then deletes the owned and rendered files it
   can prove unchanged (the lane's scripts and suites, `agent-resync.yml`, the
   rendered `agent-implement.yml`), re-renders `gate.yml`, and
   lists the seeded leftovers: the three list files above, `agent-openrouter-models`,
   `agent-review-classes` and `agent-warmup.yml`.
3. **Delete the seeded leftovers by hand.** `make harness` stays red
   (`sync --check`) until each is gone; an edited owned file is kept and listed
   the same way.
4. **Outside the repository**, by hand: delete the lane's `agent-lane`
   environment, its GitHub App variable and secrets, the subscription-token and
   OpenRouter secrets, and the `agent:go` label; create `maestro:go` when
   onboarding (§ What the project owner sets).
5. **Run `bash .claude/bin/docs-check`.** It names any pointer in the project's
   own files (its README, its own docs) into a section this release removed;
   rewrite each of those pointers.

## Bootstrap, per repository

The lane's per-repository setup: its GitHub App, the `agent-lane` environment,
the variables and secrets. It retired with the lane; what replaces it is
Maestro's own onboarding, kept outside this repository, and § What the project owner sets; § Upgrading a synced project says what to delete.

## The GitHub App

The App the lane pushed as, with its own client id variable and key. It retired
with the lane; § Upgrading a synced project says what to delete outside the
repository.

## What the retirement gave up

- **The OpenCode implementer and OpenRouter cross-family review**: Maestro's
  `cross_family_review` ships `enabled: false` in the template.
- **The warm-up workflow, the resync of open lane pull requests, salvage of an
  unfinished run, and the final gate as one runner per `PARALLEL` target**:
  Maestro runs `make all` as its own gate step.
- **The structural suite over the lane's job graph**: what survives of it is
  `.github/scripts/workflows.test.sh`, over `gate.yml` and the repository's
  workflows.

The three parity gaps the lane had over Maestro — a single issue without
`## Tests to land`, an optional `gate.ready` command, and an epic body carrying
`## Reproduction` — are closed in Maestro.
Maestro has since made `## Tests to land` optional for every issue (the
vendored contract at `6f0b59d`); the skeleton's own rule is in § A
`maestro:go` issue is a lot brief, plus its tests.
Nothing here checks `.github/agent-issue-brief` against Maestro's own reading of
a brief.

## The write boundary's core, name by name

`.github/agent-write-boundary` answers "will Maestro refuse these
paths?" for `/specify` and `make spec-check`, with a built-in core unioned with
`deny_paths` that no config can grant: at the root, the gate (`Makefile` and its
shadows, `skeleton.mk`, `.skeleton/`) and `.maestro.yml`; at every depth, what
steers git, CI or an agent (`.gitattributes`, `AGENTS.md`, `CLAUDE.md` and their
override siblings, `.github/`, `.githooks/`, `.claude/`, `.codex/`, `.agents/`,
OpenCode's config) — the leading dot required, so an ordinary `src/claude/`
package is untouched. Names compare NFKC-then-casefolded, and the boundary fails
closed: a config it cannot read, or a missing PyYAML, is exit 2, never a pass.

The escapes that shaped these: the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md).
