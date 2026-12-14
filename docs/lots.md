# Lots

How a feature is built in lots: the plan rules, the brief, the worktree and its
isolation, the wave, the integrator, and the cleanup after the merge. AGENTS.md
carries the short rules and points here; this is the reference. The launcher is
`.claude/bin/lot`. The commands behind it — `make lot`, `make lot-list`,
`make lot-remove` — refuse with a clear message while the lots module is off.

## Planning in lots

Write the plan so several builders can run at once. Split the work into **lots**
— one builder's whole batch — and say what makes them independent at plan time,
where saying it is cheap:

- **The seams are decided in the plan, before the fan-out**: shared types,
  signatures, file paths, the config contract.
- **A lot owns its files exclusively.** No two lots running at once write the
  same file. **The shared registry files stay the integrator's** — the barrel
  export, the router table, the schema index, the lockfile, the migration list.
  **Migrations with no list file** — a directory read by glob or embedded — are
  the same hazard unseen: two lots each add number `0042` under different names,
  git reports no conflict, and the integrator numbers them at merge.
- **Lots run in waves.** Everything in a wave runs at once, and the next wave
  starts when the previous one is integrated. Cap the width at what you can
  brief well and integrate in one sitting; nothing has measured the right
  number.
- **Not too small — this is the rule that gets broken first.** A lot is at least
  a commit's worth of work and reviewable on its own. Three disqualifiers, and
  any one of them means it is not a lot: it changes behaviour, fixes a bug or
  changes untested code and you cannot name a test it lands; the brief costs more than the work; it
  cannot be described without describing its neighbour. Fold it into a neighbour, or do it inline. **Never split to raise
  the count** — invented independence is paid for at integration, by the one
  agent that cannot parallelise, and a wave of six trivial lots is slower than
  two real ones once the briefs, the worktrees and the reviews are counted.
- **Lots are an execution plan, not a delivery plan.** They are not checklist
  items and are never ticked. The issue's checklist tracks what merges; lots
  track who builds what inside it.

## Delivery units

A lot is how a change is built; a **delivery unit** is what merges: a standalone
issue, one pull request, or an epic, whose lots ship as one pull request. The
`specify` skill plans the units of a whole session together: every epic and
issue it files in one run.

- **Standalone by default.** Use an epic only when merging any of its lots alone
  would leave the default branch invalid or behaviourally incomplete in a way
  that cannot be made inert, or to group independent tasks whose grouped
  standalone issue would exceed the per-step ceiling (below); a dependency or a
  preferred order alone gives standalone units.
- **A shared seam ships first, as one standalone issue** that the units reading
  it are blocked by.
- **A unit is not too small either**: a unit carries at least about 45 estimated implement minutes (a project sets the figure in the `delivery` block of `.skeleton/project.json`, `docs/project-json.md` § Sizing a delivery unit). Under it is the warning `unit-below-floor`, never a refusal, and **the fix is to group, never to re-estimate**: a session's smaller units are grouped into one unit — one issue, one pull request — their tasks listed together. A shared seam other units are blocked by is exempt, and so is any issue carrying `## Reproduction`, which stays alone. Minutes by task kind are the project's to estimate (§ Project's `Delivery sizing`).
- **Nor too big**: a unit stays under the project's ceilings, by default 1000 production lines and 90 implement minutes per step, and 400 production lines for a unit that owns a path under `.github/`, `terraform/`, `.githooks/`, `.claude/hooks/` or a migration directory `.github/agent-migrations` lists (the checked rows of `full-review`'s threshold; a project's "Cannot get wrong" paths are the planner's judgement, not checked). Over the per-step minutes it is an epic or two units; over a line ceiling it is two units, since an epic's total is the unit's. A warning (`unit-above-ceiling`, `step-above-ceiling`), never a refusal.
- **Group by what the human sees, and by risk.** Tasks that change one visible surface go together; tasks on a `full-review` run row go together, so the human review runs once for them; presentation-only tasks stay out of that group. Units are not merged merely because they own the same file (below): merge two only when they change the same function or contract, otherwise the seam ships first.
- **An epic may also group**, as a grouping tool and only when the grouped standalone issue would exceed the per-step ceiling; below it, one grouped standalone issue. Its lots are vertical slices of at least about 30 implement minutes each, built as one pull request. **An epic always keeps the human `full-review`; no project field and no grouping exempts it**, and only the human giving both `maestro:go` and `maestro:merge` waives it (AGENTS.md § Before a bot pull request merges). A lot of a grouping epic may carry `## Reproduction` (Maestro routes the implement step per lot, from the lot's own issue); a standalone issue with one stays alone.
- **An issue with an open `## Questions` is never folded into a ready unit.**
- **Every issue that describes a change (an epic, a lot, a standalone issue; a decision issue carries none) carries `Expected size: ~<N> implement minutes, ~<M> production lines`**, once, outside the recap; production lines are counted as `full-review` counts them (no tests, fixtures or docs), a lot's line is its own size (the per-step ceiling reads it; the about-30-minute size of a grouping epic's lot is the planner's judgement, unchecked), and an epic's line is the unit total. A missing line (`size-missing`) is refused at the session audit only, a malformed one (`size-malformed`) everywhere.
- **`### Blocked by` names a real seam only**, of two kinds: the issue reads a
  file the other creates, or it declares a symbol the other adds to a file that
  exists, with ``needs: `<symbol>` in `<path>` from #<n>`` (`LOT-<slug>` before
  filing) under `### Seams`, the path one of its own Reads files, the issue
  named under `### Blocked by` and, in a session, owning the path. The line is
  the declaration and the Blocked-by entry the edge, so the audit refuses one
  without the other (`needs-without-blocked-by`, `needs-from-unknown`); it never
  infers an edge from `### Owns` and never checks the symbol, and Maestro orders
  by the Blocked-by entry. A `needs:` target must be a whole token, and a
  line opening with `exists:` or `needs:` that holds a second claim of either word is `seam-multiple`, as is any line with two `exists:` words; a `needs:` word on a line that does not open with a tag is not counted. A human decision or a business question goes in the issue's
  `## Questions` section, which holds it back from `maestro:go` until it is
  answered, and is never an edge. An epic carries no `### Blocked by` of its own, its lots do: the session audit reads an epic's entry only through its lots' Reads, never through their `needs:` seams, and refuses it as `blocked-by-not-seam` otherwise. A shared file is not an edge either: two
  units that own it meet in the resync (`docs/agent-loop.md` § No file holds), and
  inside an epic overlapping writers are combined, given to one lot, or promoted
  to separate delivery units.
- **A wire contract is a seam, never an edge.** An issue that reaches another's output only across a language or process boundary (an HTTP route, a JSON payload, a code another process reads) declares it under `### Seams` with ``serves: `<field or route>` from #<n> — <shape>; sample `<literal>` `` (`LOT-<slug>` before filing), lists none of that issue's files under `### Reads` and leaves it out of `### Blocked by`. It does so only when either merge order leaves the product usable: the feature stays inert, or the consumer shows its named absent state, until both issues have landed. A consumer that cannot work, or would show a wrong value, until the producer has landed carries a real edge: a `needs:` naming the route or payload symbol in the file that defines it, with that file under `### Reads` and the producer under `### Blocked by`, never a bare entry. Its How to test shows the absent state or the sample, never the other issue's live value. This is the one exception to a shared seam shipping first as an issue the units that read it are blocked by: here the shared part is the literal sample, not a file. Both issues pin that literal sample in a `## Tests to land` case, the sample carries the unit or the scale when the field has one, and the consumer adds a case where the field is absent, read as a named state, never as nothing declared. An import stays a `needs:` seam or a read of a file the other creates. spec-audit parses no `serves:` line and each side's tests pass on its own fixture, so a contract the two sides read differently is caught by no gate: the sample pinned in both is the only automatic guard. The rule holds across delivery units; the lots of one epic keep exclusive ownership and the registry files stay the integrator's.
- **Order on one file is no edge.** Two issues that write one file meet in the resync (`docs/agent-loop.md` § No file holds), never through a `### Blocked by` entry, nor by asking `maestro:go` for one only after the other merges; a project that holds files instead of resyncing meets the same two issues as a queue wait, not as an edge. A sentence that only orders two writers of one file is deleted, never turned into a `needs:` seam. A `needs:` seam names a symbol the dependant calls or reads (a consumer that calls a route reads the symbol that defines it); one that only says where the dependant's own line goes (a mount, a registry row, a route entry) is dropped with its Blocked-by entry. A line that registers one thing in the shared file (one route, one mount) has one owning issue, since two clean patches can both add it.
- **At most one open blocker that is not an ancestor of another.** An open blocker is one not yet merged, even if it carries `maestro:go`; an ancestor of a blocker is an issue that blocker is blocked by, directly or through others. Of an issue's open blockers, at most one is not an ancestor of another of them; a second is cut by a `serves:` seam, or the two are ordered on a real seam between them, and when neither applies the plan keeps both and says why. `### Blocked by` stays complete: an entry a real seam proves is never dropped because another blocker already orders it. Maestro, where the project stacks, stacks an issue on its blocker's pull request only when that blocker is the issue's only open blocker that is not an ancestor of another, so a second such blocker costs the wait for its merge.
- **Hot files.** An issue touches a file it lists under `### Owns` and does not
  create. Standalone issues and lots are counted, never delivery units, since
  one epic holds several lots. A file three or more issues touch is flagged in
  the plan, with a split suggested: a warning, never a refusal, unless an
  epic's own lots overlap, which is `owns-overlap`.
- **The session audit runs before any GitHub write.**
  `.github/scripts/spec-audit --session <manifest>` reads every draft body with
  its symbolic id and epic, and checks them as one graph: each Reads resolved by
  the tree or a Creates of the session, each `### Blocked by` edge a real seam,
  no cycle, Owns overlap refused inside an epic only, and the reviewer tier line.
  It prints the hot-file table and the order the units ship in. Once filed, the
  same manifest with the issue numbers, under `--filed`, rechecks the filed
  graph; a unit still unnumbered, or a placeholder left in a body, is
  `session-partial`. The manifest's grammar is in the script's header.
- **Labelled one unit at a time, in that order.** `maestro:go` is asked only for
  a unit with no open `## Questions` and no `label-hold-prose` warning, and whose
  real-seam predecessors have merged, or carry `maestro:go` already or in the
  same pass on the human's yes. Then Maestro queues the unit held and builds
  its body as it stood at the label (a later change is a cancel and relaunch),
  and `maestro:merge` applied with the go waives review before the
  predecessor's result is seen. `/specify` runs only when started: a closed
  `## Questions` relabels nothing by itself.

## The lot brief

A lot brief carries five things — the goal, the files it owns, the files it may
read, the seams it must honour, and the tests it must land, which a behaviour
lot or a bug-fix lot names case by case (`AGENTS.md` § TDD) and only a
mechanical or docs-only lot may leave out, unless it changes untested code,
which owes a characterization test — and names its entry
points as `file:function`, where the builder starts, since a brief that lists
only files sends it exploring. A lot spanning three or more layers is split at a
layer boundary unless it cannot be.

**A lot that finds a seam wrong stops and says so**; it never changes the seam
itself. The integrator changes it and re-briefs, because a seam quietly adapted
in one lot is a break in another, discovered later and further away.

A lot runs the targets that mean something in a partial tree — its own tests —
and no more: a whole-repo typecheck in a worktree missing another lot's files
fails for reasons that are not the lot's. Lots that cannot be made disjoint **do
not run their tests at once**: build in parallel, test in sequence, and say so in
the brief.

For a `maestro:go` issue the same five fields are the body Maestro admits
(`docs/agent-loop.md` § The contract a brief and a run are held to); the `/specify` skill writes them.

## Worktrees and isolation

Every lot is a code-writing sub-agent, so it gets its own worktree under
AGENTS.md's rule (step 1, `<repo-root>/worktrees/<name>` only, or `.worktrees/<name>`
for a project that sets the key below).

**`make lot name=<slug> n=<1..9> [base=<ref>]` makes one**: `worktrees/<slug>`
on its own branch `lot/<slug>`, since Git refuses to check one branch out twice.
The directory is `overrides.worktrees_dir` of `.skeleton/project.json`, `worktrees`
or `.worktrees`, and `worktrees` when that file is absent; a reader that fails, or a
value outside those two, refuses before anything is made. `list` and `remove` read
no key: they find a lot where Git registers it, so a lot made under either name stays
found after a switch, and `list` prints `lots under <dir>:` before each directory's lots, with any other worktree registered there labelled as not made by lot.
It refuses before acting on a bad name or `n`, on an existing directory or
branch, when the lot directory is not ignored by the repository's `.gitignore`, and when `.env.lot` would not be ignored.

**A project that keeps its lots under `.worktrees/`** sets `overrides.worktrees_dir`
to `.worktrees`, ignores `.worktrees/` in its own `.gitignore` (the skeleton's required
ignore lists only `worktrees/`), and overrides `worktrees-under-worktrees` in § Project's
Rule overrides; the sync refuses the key without that override. The write guard already
accepts both names and keeps both its witnesses.

The `Agent` tool's own
`isolation:"worktree"`/`"remote"` is no substitute: it branches from the default
branch rather than your `HEAD`, and lands outside the one location this repo
ignores and cleans up, with none of the env setup below. A dispatched sub-agent
— `fork` included — inherits no isolation of its own.

**`make lot` copies the gitignored env files in**, since a worktree without them
silently binds default ports. **Each lot then needs its own ports and its own
database**, or the second lot to run its tests collides with the first —
intermittently. So the copy drops the keys in `LOT_ENV_STRIP` — by default the
port and the database URL, `DEFAULT_STRIP` in `.claude/bin/lot`; an appended
override would be dead under a first-wins env loader — and writes `.env.lot`
with `LOT_NAME`, `LOT_N` and `LOT_PORT_OFFSET`; **the project's env loader must
read `.env.lot`**, or the lot's values never reach the app. The project's own
isolation — a database per lot, ports from the offset — goes in
`LOT_HOOK_CREATE` and `LOT_HOOK_REMOVE` (§ The hook contract below); AGENTS.md
§ Project lists the per-lot overrides.

- **Isolation axes that must move together** — a dev-server port and the proxy
  target it points at, a database and the URL that names it — are derived from
  the one offset in one hook, never set separately.
- **A fresh worktree has no installed dependencies**, so a pre-commit hook that
  runs project tooling makes it uncommittable: install them in
  `LOT_HOOK_CREATE` or by hand, never bypass the hook.
- Without a create hook the stripped keys are absent, and `make lot` says so.
- Give each live lot its own `n`: `make lot-list` warns when two share one.
- Run every command from inside the worktree, and **hand the developer the
  absolute path** `make lot` prints: `cd /abs/path/to/worktree && …`.
- **`make lot` also builds the lot's code index** when it can (§ The code index
  below), and the brief then names the `sync` command that keeps it fresh.

## The code index

`.codegraph/` is gitignored, so a new worktree has no index of its own, and
`codegraph status` run there reads the main clone's index, of another branch,
with a warning. **`make lot` runs `nice codegraph init -y <worktree>`** when the
codegraph module is on, `codegraph` is on `PATH`, `CI` is unset, the repository
ignores `.codegraph/` and the worktree has no index yet. Otherwise it says
nothing, except a one-line note in two cases: `.codegraph/` is not ignored,
since an index there would read as uncommitted work and `make lot-remove` would
refuse the lot; or `CODEGRAPH_DIR` is set, since codegraph then writes its data
somewhere none of these checks look. An index that fails, or that waits too long
for another, never fails the lot: a one-line note names the retry.

**An index is `.codegraph/codegraph.db`**, which is what codegraph's own
`isInitialized` reads: an init that dies half-way leaves `.codegraph/` without
it. Such a partial directory is rebuilt by `create` and `lot index`, and refused
by `lot sync`, since a `codegraph sync` there walks up to the main clone's
index. A failed init's database is removed, so the retry starts clean.

**The init never installs git hooks.** When codegraph believes its file watcher
is off (`CODEGRAPH_NO_WATCH=1`, a WSL `/mnt` drive), `codegraph init -y`
installs `post-commit`, `post-merge` and `post-checkout` sync hooks into
`git rev-parse --git-path hooks`; with this repository's `core.hooksPath` that
is the worktree's own tracked `.githooks/`. Reproduced with CodeGraph 1.6.0:
`CODEGRAPH_NO_WATCH=1 codegraph init -y <worktree>` left three untracked hooks
there, which makes the lot dirty and runs syncs outside the lock below. So the
script runs init with `CODEGRAPH_NO_WATCH` unset and `CODEGRAPH_FORCE_WATCH=1`,
which turns that fallback into a no-op; the same command through
`.claude/bin/lot index` left the tree clean. As a safety net, a change to the
worktree's `git status` or to its hooks directory across a run is reported in
one line.

**One codegraph run at a time per repository**: `.claude/bin/lot` takes the lock
`codegraph-index.lock` in the git common dir (`git rev-parse --git-common-dir`),
waits up to `LOT_INDEX_WAIT` seconds (default `DEFAULT_INDEX_WAIT` in the
script) for another run, and takes over a lock whose process is dead, or which
has had no pid for `LOCK_NO_PID_STALE` seconds. A `TERM`, `INT` or `HUP` kills
the running codegraph before the lock is released.

A worktree `make lot` did not make — a reviewer's detached tree, an agent's
own — gets the same through **`.claude/bin/lot index <path>`**, which refuses,
with the reason, where `make lot` would have stayed silent. The path must be the
root of a working tree of this repository, the main clone included: a tree whose
`git rev-parse --git-common-dir` differs from the caller's is refused, by `index`
and `sync` alike, before the lock is taken or codegraph runs. The script unsets
`GIT_DIR`, `GIT_COMMON_DIR`, `GIT_WORK_TREE` and `GIT_INDEX_FILE` first, since git exports
some of them to its hooks (`GIT_INDEX_FILE`, and `GIT_DIR` in a linked worktree) and they would make every tree answer as this one.

**The index is only as fresh as its last `init` or `sync`.** Measured with
CodeGraph 1.6.0 on a detached worktree of this repository, by committing a new
file, then checking out the commit before it, and querying after each step
(`codegraph query <symbol> -p <tree>`): no watcher runs for a worktree (one runs
only under an MCP server serving that path), the query missed the new symbol
after the commit and still found it after the checkout had removed it, and
`codegraph status -j <tree>` reported `pendingChanges` at zero throughout, so
the status is no evidence of freshness. `codegraph sync <tree>` fixed both. So
**run `.claude/bin/lot sync <path>` after a commit, a rebase, a checkout or an
edit you want to query**, under the same lock and guards. The index itself is
ignored, so it never counts as uncommitted work: a lot indexed this way still
goes with `make lot-remove`, and a reviewer's tree with a plain
`git worktree remove`. Hooks codegraph wrote into a tracked hooks directory
would count, which is why the init above never lets it.

## Building a wave

**One builder per lot, and a wave's lots all run at the same time**, each in its
own worktree and on its own branch: exclusive file ownership does not make a
shared tree safe, since formatters, generators, snapshots, lockfiles and
whole-repo test runs all cross lot lines. With model-routing on, the builder is a cheaper model than the
planner and the reviewer (`docs/pipeline.md` § Model routing). A wave is spawned
in a single message — sub-agents launched one call at a time run one at a time.

**An agent that cannot run lots at once does not pay for them.** It builds them
in sequence, in one tree, and reviews the assembled diff — no worktree per lot,
no brief, no lot review.

**The integrator merges each lot into the feature branch; the commit that lands
the feature is still written by hand, at the commit step.** The builder commits
its own lot as narrative-free git — a ref to diff the lot against — and **those
commits are squashed into the hand-written one**, so what reaches `main` is never
a row of hollow messages. A lot commit is outside the rule that git is not worth
delegating: it is a ref with no narrative in it, like bulk mechanical git. The
lot merges are not the merge of the pull request and need no permission: the line
is `main`.

**Building in lots is the one exception to the gate**: nothing on a lot branch
is gated, nor is the integrator's merge of each wave into the feature branch.
The run of record stays the one on the integrated tree, just before the pull request is marked ready (`AGENTS.md` § Gate).

## Reviewing lots

**Anything built in lots is reviewed without a door**: once per lot, and once on
the assembled diff. A lot's review is the one review of its branch, and the
assembled diff is reviewed on Opus whatever it contains — a composition defect
is the one no lot review could have seen. What each review is — `full-review`
with the codex module on, `oss-reviewer` alone without it — and how many cycles
follow are the two review budgets, with the review rules. With the review module
off there is no reviewer to spawn: the integrator re-reads each lot's diff, then
the assembled one, against § Conventions before freezing (pipeline step 4).

## After the merge

A merged pull request leaves every `lot/*` branch and worktree it spawned; a
stale worktree holds real credentials, and the next `make lot` refuses a name
that survived:

```bash
make lot-list                                  # the lots still checked out
make lot-remove name=<slug>                    # per lot: its remove hook, worktree and branch
```

`make lot-remove` runs `LOT_HOOK_REMOVE` first, then removes the worktree and the
branch. It refuses a lot you are standing in, one with uncommitted changes, one
not merged into your `HEAD`, and a directory git does not register as a
worktree; discarding unmerged work is a `git branch -D` the human types.
`make lot-list` reporting no lot is the check that this step happened; a worktree it labels "not made by .claude/bin/lot" is a stray, not a lot, and is removed by hand.

## The hook contract

`LOT_HOOK_CREATE` runs once the worktree exists, `LOT_HOOK_REMOVE` before it
goes. Each is a shell command run through `sh -c`, and:

- **It runs from the main repo root**, not the worktree. A hook that touches
  anything worktree-local — a migration, an install — must `cd "$LOT_DIR"`
  first.
- **Four variables are exported**: `LOT_NAME`, `LOT_N`, `LOT_PORT_OFFSET`
  (always equal to `LOT_N`) and `LOT_DIR`, the worktree's absolute path.
- **The lot env file is written before the create hook runs**, so the hook
  appends to it rather than creating it.
- **A failed create hook leaves the worktree behind**, and says so. The remove
  hook must therefore tolerate whatever half the create hook got through.
- **The remove hook runs while the worktree still exists**, and a failure of it
  removes nothing: fix the hook and run `make lot-remove` again.

## The lot env file

`.env.lot` in the worktree carries `LOT_NAME`, `LOT_N` and `LOT_PORT_OFFSET`
and is where a create hook appends the lot's own values. `make lot` refuses to
start unless the repository's `.gitignore` ignores it.

**`LOT_INFO`** is an optional line the create hook may append there: names,
never credentials, that `make lot-list` prints after the branch, for example
`LOT_INFO=api:8081,web:4201,db:app_lot_auth-api`. Only the characters
`A-Z a-z 0-9 _ . : , / = + -` are allowed, at most 120 of them: no space and no
`@`, so a `user:password@host` URL never prints. A value outside that shows as
`(LOT_INFO refused)`, never as itself; an absent or empty one changes nothing.

**The project's env loader must read it**, after or instead of `.env`. A loader
that never opens `.env.lot` never sees the lot's database or ports, and the app
silently binds its defaults — the failure `make lot` exists to prevent. A hook
that needs a value itself — a migration run — passes it explicitly and never
relies on the loader.

## Stripped keys

`make lot` copies the **gitignored** env files into the worktree and drops the
keys in `LOT_ENV_STRIP` from those copies (default `PORT DATABASE_URL`). Env
loaders are commonly first-wins, so a value appended after an inherited one is
dead: **once stripped from the copies, a key's only occurrence among the
gitignored env files is the line the hook writes to `.env.lot`.** Two limits:

- A key the hook sets but `LOT_ENV_STRIP` does not name is not stripped, and
  the inherited value wins under a first-wins loader. Name every key the hook
  writes.
- **A tracked env file is never stripped**: it arrives with the checkout, and
  the copy step skips anything git does not ignore.

## A database per lot

A Postgres database per lot, as one script the hooks point at. `make lot`
reads the three variables from its environment, so in the project's `Makefile`
they are exported, with no quotes around the values:

```make
export LOT_ENV_STRIP   = PORT DATABASE_URL WEB_PORT API_PROXY_TARGET
export LOT_HOOK_CREATE = sh scripts/lot-db.sh create
export LOT_HOOK_REMOVE = sh scripts/lot-db.sh remove
```

A name left unexported never reaches `make lot`, which then falls back to its
default strip list — silently — and runs no hook.

```sh
#!/bin/sh
# scripts/lot-db.sh — a database and a port pair per lot
set -eu
PSQL="psql -X -v ON_ERROR_STOP=1 -h localhost -U postgres -d postgres"
PREFIX="app_lot_"
MAX_IDENT=63                                  # Postgres truncates silently past this
DB="$PREFIX$LOT_NAME"                         # unmapped: auth-api and auth_api stay two
TEMPLATE="app_template"                       # outside app_lot_, so no lot name can reach it
API_PORT=$((8080 + LOT_PORT_OFFSET))          # one offset, one place
WEB_PORT=$((4200 + LOT_PORT_OFFSET))

# LOT_NAME is [a-z0-9_-], validated by .claude/bin/lot, so a quoted
# identifier is safe and keeps the name exactly as given.
case "$1" in
create)
  if [ "${#DB}" -gt "$MAX_IDENT" ]; then
    echo "lot name too long: $DB exceeds $MAX_IDENT bytes" >&2
    exit 1
  fi
  $PSQL -c "CREATE DATABASE \"$DB\" TEMPLATE \"$TEMPLATE\";"
  url="postgres://postgres@localhost:5432/$DB"
  {
    printf 'DATABASE_URL=%s\n' "$url"
    printf 'PORT=%s\nWEB_PORT=%s\nAPI_PROXY_TARGET=http://localhost:%s\n' \
      "$API_PORT" "$WEB_PORT" "$API_PORT"
    printf 'LOT_INFO=api:%s,web:%s,db:%s\n' "$API_PORT" "$WEB_PORT" "$DB"
  } >>"$LOT_DIR/.env.lot"
  # The clone carries the template's migration level, not the base's. The URL
  # is passed explicitly: this hook never relies on the env loader.
  (cd "$LOT_DIR" && DATABASE_URL="$url" make migrate)
  ;;
remove)
  # A name over the limit was refused at create, so no such database exists.
  [ "${#DB}" -le "$MAX_IDENT" ] || exit 0
  $PSQL -c "DROP DATABASE IF EXISTS \"$DB\";"   # absent when create failed early
  ;;
*)
  echo "usage: $0 create|remove" >&2
  exit 2
  ;;
esac
```

**`CREATE DATABASE … TEMPLATE` fails while anything is connected to the
template**, and a dev server is always connected to the database it serves. Use
a dedicated template database nobody connects to — `app_template` above,
refreshed from the dev database by a make target when the schema moves — or
stop the dev server before `make lot`.

**Why the name is not mapped.** Folding `-` to `_` makes `auth-api` and
`auth_api` one database, and removing either lot would drop the other's. The
name keeps its characters inside a quoted identifier instead, and a name whose
identifier exceeds Postgres's 63-byte limit is refused, since Postgres would
truncate it and two long names could then collide.

The web port and the proxy target it points at come from one offset in one
place: set separately, they drift apart, and the lot's front end quietly talks
to another lot's API. Names, ports, the template database and the migrate
command are the project's; the shape is what carries over. `LOT_NAME` reaches
`psql` inside a statement, which is why `.claude/bin/lot` validates it as
`[a-z0-9_-]` before any hook runs.
