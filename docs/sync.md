# The skeleton sync — reference

`AGENTS.md` § Port the skeleton into a project is the rule; the three commands
are in § Importing into an existing project, who owns what in § Who owns each file. This is what
`.skeleton/sync` does underneath, what it refuses, what `--check` holds, and the
bounds it states rather than leaves to be discovered. `.skeleton/project.json`
field by field and the CI reference are in `docs/project-json.md`.

## Who owns each file

`.skeleton/manifest` says which kind each file is; its header is the grammar.

| Kind | On a sync | In the project |
| ---- | --------- | -------------- |
| **owned** — hooks, launchers, agents, skills, the scripts `/specify` and Maestro's publisher run and their suites, the repository checks in `.github/scripts/`, `close-done-issues.yml`, the path rules `.claude/rules/skeleton-*.md`, `skeleton.mk`, `.skeleton/` (the sync, the renderer, the templates, the merge helpers), the skeleton's docs | overwritten; deleted when the skeleton deletes it, unless it was edited here; an active file of a module that is off is withheld (§ Modules) | never edited — a fix goes upstream. An owned directory's files overwrite a project's files of the same path; the project's other files there are left alone |
| **rendered** — `gate.yml` and `gate-on-demand.yml` | regenerated from the owned template in `.skeleton/templates/` and the project's `.skeleton/project.json` | never edited — the change goes in `project.json`, then `make skeleton-render` |
| **merged-settings** — `.claude/settings.json` | every entry `.skeleton/required-settings.json` lists that is missing or altered is added; nothing of the project's is reordered or removed, except an entry named in `retired.allow` or a clean copy of an off module's entry (§ Modules), which the sync prints when it removes it; a required `permissions.deny` entry the project lists in `.skeleton/settings-lift` is not added (§ Lifting a required deny) | the project's, beside the skeleton's required entries |
| **merged-codex** — `.codex/rules/default.rules` | the block between `# skeleton:begin` and `# skeleton:end` is replaced — the Codex form of the `Bash` entries the skeleton requires in `settings.json` — and the sync refuses when that would drop a forbidden or prompt rule put inside it | everything below the block |
| **merged-gitignore** — `.gitignore` | the block of `.skeleton/required-gitignore`, between `# oss-skeleton:gitignore:begin` and `# oss-skeleton:gitignore:end` — markers of its own, so a section of the project's between generic `skeleton:` markers stays its own — is replaced where it is; a file without one gets it appended after its last line, every line of its own left in place; an absent file becomes the block alone | every line outside the block |
| **seeded** — `Makefile`, `CLAUDE.md`, `.codex/config.toml`, `.skeleton/project.json`, `.skeleton/rules.project.tsv`, `.skeleton/settings-lift`, `.skeleton/gcloud-read-narrow` (the gcloud read forms the project removes: `docs/guards.md` § The gcloud read wrapper), `.github/agent-migrations`, `.skeleton/project-spec-check` (a no-op stub, the project's own check of a lot body: `docs/agent-loop.md` § The project's spec checker; never listed for a hand diff, being entirely the project's) | copied only when absent; listed for a hand diff when the skeleton's copy differs — with the lock's commit at hand, only when the skeleton's copy changed since, and then as that change (`git diff <old>..<new> -- <file>`), since a project's own edits are not news; an upstream change is announced on one sync only, the lock moving forward on it, so to see it again run that `git diff` from the previous lock's commit. With no such commit, or when `.skeleton/manifest` changed since it (a path may have become seeded with its bytes unmoved), every file is listed with the whole-file comparison. `.skeleton/project.json` is listed only while the skeleton's renderer refuses it, since a filled one differs from the skeleton's by design, and the `Makefile` as § The bounds says. **`.skeleton/project.json` is seeded from `.skeleton/seeded/project.json`**, an owned file of its own, never from the skeleton's own `.skeleton/project.json`, which configures the skeleton itself (its tags-only mode, say) and is not what a new project starts from; the seed never holds `release_tags`, `features` or `preview`. **A never-synced template copy's file is replaced by the seed**: with no `.skeleton/lock`, a regular file (never a symlink) that holds bytes the skeleton shipped at that path — the synced commit's or an earlier commit's — and differs from the seed becomes the seed, asking nothing, through the generated-file path of the module answers (staged, symlink-checked, rolled back with the rest); `--preview` lists it as `would write: … (replaced by the seed …)` and the sync prints one line naming it. A file that matches no shipped version is the project's own and stays, a project with a lock is never touched, and a shallow skeleton checkout, which cannot match history, **refuses** before writing anything, naming the full clone, since a sync that went on would write the lock and the retry would no longer be a first sync; an edited file is kept as the project's own, and the sync says so in one line, the preview in a `note:` line that is separate from `would write:` (the file is still rewritten by the module answers; only the seed is not used); a copy checked out with CRLF line ends looks the same, so check it. `--adopt-rendered` is refused while the seed replaces the file, since it adopts the project's own config | the project's |
| **skeleton-only** — tracked in the skeleton, never shipped to a project; the members are listed in the header of `.skeleton/manifest`. The licence files at the root (`LICENSE`, `CONTRIBUTING.md`, `SECURITY.md`) are skeleton-only, and the MIT notice ships as the owned `.skeleton/LICENSE` | never shipped, never locked, and it wins over an owned or seeded pattern that also matches. A copy the project already holds goes when its bytes match any version the skeleton shipped — the synced commit, an earlier commit touching the path, or the lock's — so a template copy made at an older commit, which has no lock, goes too; a file matching none stays and is printed as matching no version the skeleton shipped; `--preview` lists each such file as `would delete:` or `would keep:` (§ Modules). A path the retirement ledger retires as `seeded` is never deleted, whatever its bytes. `.maestro.yml` and its mirror `.skeleton/seeded/maestro.yml` are members (`docs/agent-loop.md` § The held config and deleting a project's own `.maestro.yml`): a copy no lock records (every project's, since the file was seeded) is removed when unmodified, an edited or filled one is kept with a `kept` line on every sync, and the old owned mirror is removed from projects too, only when unchanged since the last sync (an edited mirror is kept by the lock walk's "edited here" list). After the removals the sync prints one line telling the project to check its own files for references to the removed paths (an old README linking the removed decisions file, say) | the project's own history under those paths, untouched |
| **`AGENTS.md`** | the block between the markers is replaced, composed for the modules that are on (§ Modules) | everything outside the markers |

**The `skeleton-` prefix in `.claude/rules/` is reserved for the skeleton.** The
manifest's `owned .claude/rules/skeleton-*.md` expands to the path rules the
skeleton tracks, so a project's own rule under any other name
(`.claude/rules/myproj-x.md`) is never read, replaced or removed by a sync. A
project file at a path the skeleton ships under the prefix is the skeleton's:
like any project file at an owned path, the sync refuses until it is moved
aside or `--replace-owned` overwrites it (§ The project's own file at an owned
path).

## Importing into an existing project

**A project that changes its workflows does so in one file, `.skeleton/project.json`**,
then `make skeleton-render` (`.claude/rules/skeleton-github.md`). **A sync that
would render over a hand-kept `gate.yml` refuses**, writing nothing: move the
file's toolchain steps into `project.json`, diff a render against the file, then
sync again with `--adopt-rendered`. **A sync that would overwrite a file of
the project's own at a path the skeleton owns refuses too**, writing nothing:
`--preview` lists each as `would refuse:` (§ The project's own file at an owned
path).

In order. A template copy runs step 1 first: right after `AGENTS.md` § Setup's
`core.hooksPath`, before it fills in or renders `project.json`, because a copy
that renders its workflow before syncing meets the adoption guard once the
template has moved, and only `--adopt-rendered` passes that guard, which
`/skeleton-sync` never does. It then skips steps 2, 5 and 6: its `Makefile`
already includes `skeleton.mk` and defines `PARALLEL`, and `AGENTS.md` § Setup's
per-clone lines are steps 5 and 6. It still owes steps 3 and 4 and the
`Makefile`'s gate targets. A copy carries no `.skeleton/lock`, so until its
first sync writes one, `make harness` checks only the rendered files and an edit
to a skeleton-owned file goes unnoticed (§ The lock and `--check`). **It also runs
the skeleton's own rendered workflows until then**, since its `project.json` is the
skeleton's own file (which may select the tags-only mode): sync first, because the
first sync replaces that file with the seed and re-renders from it (§ Who owns each
file).

1. A template copy runs `/skeleton-sync` from a Claude Code session opened in
   the project: it fetches the skeleton through the cache of § Updating from a
   pinned skeleton commit. An existing project's first import keeps the session
   in a skeleton checkout, because it has no `skeleton.mk` yet. Run the sync
   **from a skeleton checkout**, on a clean tree, and review its
   diff. Use `/skeleton-sync <project>` from a Claude Code session in a full
   checkout of the skeleton; without Claude Code, the same route is the plain
   command below, which refuses until every module is answered (§ Modules):
   write the answers file it prints outside both trees and pass
   `--features-from <file>`, plus any `--retire module-<slug>` flag a later
   refusal names. The plain command stays the one for a project whose modules
   are all answered:

   ```bash
   git -C ../oss-skeleton pull               # or clone OSS-Ventures/oss-skeleton there
   ../oss-skeleton/.skeleton/sync .          # refuses a dirty tree, so the diff is only the sync
   git diff                                  # review it, then commit it on a branch
   ```

2. In the `Makefile`, delete the targets the sync says `skeleton.mk` now
   defines, and add `include skeleton.mk` and a `PARALLEL` (`AGENTS.md` § Gate).
3. Fill in `AGENTS.md` § Project. A project that hand-merged these rules before
   moves its own values there and deletes the old copy; its own decision entries
   stay in the decisions doc § Project names.
4. Fill in `.skeleton/project.json`, then `make skeleton-render`.
5. `git config core.hooksPath .githooks`.
6. `make doctor`, until it prints no `✗` line.

A project line of `.gitignore` that must win over the skeleton's block — a
negation — goes below the block's end marker (§ The `.gitignore` block).

**Read what a sync prints**, from its first lines: an edit of yours to a
skeleton-owned file that it put back, or a file of yours it replaced under
`--replace-owned`, each with the diff of what was lost — printed before the
listing of changed paths, so they are read first — and every field the
skeleton's § Project gained that yours lacks — the sync never writes § Project,
so those are yours to add (§ What a sync says).

**A release that retires files names a group**: the sync refuses until
`--retire <group>` (§ Retiring a file the skeleton used to ship).

## Updating from a pinned skeleton commit

A project that already holds `skeleton.mk` updates with no skeleton checkout
beside it:

```bash
make skeleton-update REF=<40-hex sha>
```

`REF` is the full 40-character SHA in lowercase hex, as the lock holds it, of a
commit on a branch or tag the remote advertises. An empty `REF` is refused and
names the commit the remote's default branch is on now. The remote is
`SKELETON_REMOTE`, the canonical skeleton by default; a fork sets it in the
project's `Makefile`, the environment or the command line. A private remote
needs `gh auth setup-git` first, because git never prompts here.
A remote that is a local path is resolved to its absolute path (a relative one
is relative to the project, where make runs) and must be an existing
directory. A credential in the remote's URL (`https://user:token@host/…`) is
never printed: refusals show the URL without it.

`.skeleton/update` fetches the remote into a per-machine full clone, places a
detached worktree on `REF`, and runs that tree's own `.skeleton/sync` on the
project, unchanged and with no flag. It shows no preview and asks nothing: a
module awaiting an answer, a retire group or a `would refuse:` path (§ The
project's own file at an owned path) makes the plain sync refuse, so use
`/skeleton-sync` in a session opened in the project for those; it takes the same
route (`make skeleton-update-prepare`) and keeps its questions, preview and
consent; it gives `REF` through the environment, so a project `Makefile` that
itself assigns `REF` with `=` or `:=` overrides it, and the checkout route
applies. In a fork, or a local clone of the skeleton under another origin, the
project reads as a project, so `make skeleton-update` there is a real sync of
`SKELETON_REMOTE`'s skeleton with no preview; the tree was clean, so git recovers
every file.

**The cache** is `${XDG_CACHE_HOME:-$HOME/.cache}/oss-skeleton/<key>`, where
`<key>` is the first 16 hex characters of the sha256 of the remote string.
Inside: `clone/`, the full clone (never deleted automatically, and refused when
its `origin` is not the remote), and `trees/<sha>/`, one worktree per `REF`,
created once and never moved. A tree that is edited or on another commit is
recreated. The `git -C '<tree>'` commands a sync prints stay valid while the
tree is kept.

**The lock** is the directory `<cache>/lock`. A second update on the same remote
is refused at once, naming it: the script never waits. A killed run leaves it
behind; remove it. Two updates of the same project at once are not supported.

**Three refusals on lineage**, each before anything is written in the project:

- the project's last synced commit is not in the clone (a fork, or
  `SKELETON_REMOTE` changed);
- it shares no history with `REF`;
- it is not an ancestor of `REF`: an update never goes back. The refusal names
  the commit of the remote's default branch to pass.

The first two name the way through: the sync from a full checkout of the wanted
skeleton, through `/skeleton-sync` in a session opened there (§ Importing into
an existing project), which keeps the preview and the consent. No flag forces a
refusal. A template copy's first sync has no lock, so there is no lineage to
check; the sync's own collision refusal guards it.

**Pruning** is yours: the cache grows by one tree per `REF`.

```bash
git -C <cache>/clone worktree remove <cache>/trees/<sha>
git -C <cache>/clone worktree prune
```

## Setting up a clone

`make doctor` is the check that a clone is actually set up, and it exists
because every guard in this repo fails open (`docs/guards.md` § `make doctor`).
In an oss-skeleton checkout, `bash .githooks/protected-branches.test.sh` verifies the branch guard alone; a project does not receive it (`*.test.sh` is skeleton-only).
`✗` lines are blocking and fail it, make exiting 2; `·` lines are informational
and leave it passing. A project adds its own checks with `DOCTOR_HOOK` in its
`Makefile`: when non-empty, `doctor` runs it as its own `sh -c` program after its
own checks. Make reads it first, so a shell `$` is written `$$`, a `#` ends it,
and it stays on one line, a longer check going in a script it names. The hook
prints its own `✗` and `·` lines, and a non-zero exit fails `doctor` like any
`✗`.

## What a sync writes, and what it refuses

Everything is read from the skeleton's commit, never its working tree, so the
commit the lock records is the one whose bytes and modes were copied; the
checkout must still be clean, since only the commit travels.

**Every file is generated before the first write**: each rendered output, the
merged settings, the Codex rules and the `.gitignore` are produced in a
preflight, so an invalid `project.json` or a helper's refusal writes nothing.
Each file is then staged inside the target and moved into place, and a move
that fails puts back every file moved before it.

**Every write stays inside the target, or nothing is written.** Before the first
copy, the sync refuses:

- a target that is not a repository root;
- a symlink anywhere on the path of a file it would write;
- a path it would write that the target's git ignores (it would never be
  committed);
- a machine with neither `shasum` nor `sha256sum`;
- anything other than a file where a file is written, or other than a directory
  above it;
- a file the skeleton renamed by case only — on a case-insensitive filesystem
  git cannot see that rename, so the sync prints the one `git mv -f` to run
  first;
- the project's own file at a path the skeleton owns, unless `--replace-owned`
  is given (below);
- an entry of § Project's `Rule overrides` that `.skeleton/agents-block
  overrides` refuses (a locked, unknown, retired, duplicate or empty rule), and
  a key of `.skeleton/project.json` set away from its default while the rule
  bound to it is not overridden there, or that `.skeleton/render_overrides.py
  --bound` cannot read: each is read before the first write and ends with
  "nothing was written" (`docs/instructions.md` § Overriding a rule). The
  overridden rules' extents are then dropped from the block the sync writes; a
  tree with no ledger, or a project with nothing overridden, is written exactly
  as before.

### The project's own file at an owned path

An owned path the lock has no stamp for — every one on a first sync, and one
newly owned upstream after it — holding bytes no skeleton commit held (CRs
stripped or not) is the project's own file, never an edit to a skeleton copy.
Overwriting it would lose it, so the sync refuses before writing anything,
listing each path as holding the project's own content at a path the skeleton
owns, and ending with `Nothing was written.` It is judged against the history
this skeleton checkout holds, so a project copied from a newer skeleton than
the checkout lists that skeleton's newer files too: the message says to pull
the checkout first, and `--preview` repeats the shallow warning. The way through, per path: move or
rename it, keeping what the project needs in a file of its own, and commit that
— the sync refuses a dirty tree — then sync again; or sync again with
`--replace-owned` to overwrite them with the skeleton's copies, each then named
`replaced the project's own <path> with the skeleton's copy (--replace-owned)`
with the command showing what was lost (§ What a sync says). The Codex upstream
copy (`.skeleton/upstream/<path>`) is judged against the skeleton's own rules
file the same way, and so is the `AGENTS.md` block when the lock has no stamp
for it: a block that is neither the one the sync would write nor one any
skeleton commit held (CRs stripped) is listed as `AGENTS.md (the skeleton
block)`; bare markers with nothing between them hold nothing to lose.

Not a collision: a file holding bytes some skeleton commit held — a template
copy made at an older commit — which is replaced as before, whatever its
executable bit; and a file the lock stamped, whose edit is put back with the
local-edit notice. From a shallow skeleton checkout the refusal says each path
was matched against the history that checkout holds only, so it may still be an
older skeleton copy: clone the skeleton fully before moving anything.

A seeded file the project keeps as a symlink is left alone and listed; a symlink
on the path of `project.json` or of a merged file is refused, written or not,
because `--check` refuses to judge a file outside the repository. A
skeleton-deleted file is removed only when it is tracked here and still holds
the skeleton's bytes.

## Lifting a required deny

A project that knows a path is safe, such as tracked non-secret variable files,
lifts the skeleton's `Read` deny for it in `.skeleton/settings-lift`, a seeded
file: one exact entry per line, blank lines and `#` lines ignored, shipped
holding only a header comment (which lifts nothing).

```text
# non-secret, tracked: the per-environment variable files
Read(//**/*.tfvars)
```

- **Only a required `permissions.deny` entry lifts.** Never an ask or allow
  entry, never a hook, so the hook registrations and the infrastructure ask rules
  have no escape hatch. A line that is not exactly one of the required deny
  entries refuses the sync (`make harness` fails on it through `--check`), writing
  nothing, so a typo cannot silently lift nothing.
- **A lift is as wide as its entry.** `Read(//**/*.tfvars)` is
  filesystem-absolute and glob-wide: lifting it opens `Read` of every `*.tfvars`
  on the machine, other repositories' included. Each report line says so:
  `(applies to every matching path on this machine)`.
- **`*.auto.tfvars` keeps entries of its own.** `Read(//**/*.auto.tfvars)` and
  `Read(//**/*.auto.tfvars.json)` are required beside the `*.tfvars` pair, so
  lifting the pair leaves the files `docs/terraform.md` keeps local closed, and
  the sync still adds both. The broad entry also matches an `*.auto.tfvars`
  file, so a project that commits one lifts the broad entry and the narrow one,
  both; lifting only the narrow one opens nothing.
- **The lift file is read as a regular file only.** A symlink, a link on its
  path or a non-regular file is refused by the sync, `sync --check` and `make
  doctor` before it is read, naming the path and never its content. The file
  splits on newlines only, an entry line outside printable ASCII is refused, and
  a refused line is named by number, its text repeated only when it is shaped
  like a permission entry.
- **The lift is visible.** Every sync prints `lifted by .skeleton/settings-lift:
  <entry>` for each, `sync --check` counts a lifted entry as satisfied, and
  `make doctor` prints a `·` line for each.
- **It only stops the entry being added.** One `.claude/settings.json` already
  holds stays until the project deletes it by hand — the sync and `make doctor`
  say `lifted, but still held in .claude/settings.json — delete it by hand to
  take effect` — and the secret-dump guard
  (`docs/secret-dump-guard.md`) is a separate layer that a lift does not touch.
- **Codex has no counterpart.** The skeleton's block of
  `.codex/rules/default.rules` carries `Bash` rules only, no `Read` deny, so
  there is nothing to lift there.

## The lock and `--check`

The sync writes `.skeleton/lock`: the skeleton commit, and per owned file and
rendered output its hash and executable bit, plus a hash of the block and, with
modules, of the selection (§ Modules), and, when a rule is overridden, of the
sorted override ids (the `overrides#skeleton` entry) — and
keeps the skeleton's own Codex rules, locked, at
`.skeleton/upstream/.codex/rules/default.rules`.

`make harness` runs `.skeleton/sync --check`, which fails on any of these
changed here — the edit the next sync would silently revert:

- an owned file or the `AGENTS.md` block edited;
- the `Rule overrides` of § Project refused, a bound key set with its rule not
  overridden, or the override ids changed since the last sync (an id added or
  removed; an edited rule text goes unseen), or a lock with no entry while one
  is overridden; a tree with no lock and nothing overridden stays green;
- the module selection in `project.json` refused by `.skeleton/features check`,
  or changed since the last sync, and an active file of an off module still
  present (§ Modules);
- a rendered output that is not what `project.json` renders, or whose mode
  changed;
- `.claude/settings.json` missing or altering a required entry the project has
  not lifted (§ Lifting a required deny), or setting `disableAllHooks`;
- the Codex block differing from the upstream copy;
- the `.gitignore` block missing, or differing from
  `.skeleton/required-gitignore`.

Its message names the way back: `git checkout -- '<path>'` while the edit is
uncommitted, the skeleton's sync once it is committed — the sync alone for the
`AGENTS.md` block, since a checkout of the file would drop the project's own
edits too.

A template copy carries no lock, so its first sync is what turns the owned-file
check on, and it is the step 1 that runs first, through `/skeleton-sync`
(§ Importing into an existing project); the generated files are checked from the
first copy.
**One rule says whether a project has a lock**, in the sync, `make doctor` and
`.skeleton/features` alike: a regular file, not a link, holding a
`source <40 hex>` line. An empty or source-less file is no lock, so its sync is a
first sync; a link or special file at that path is refused before it is read.

**Which files are the skeleton's.** `.github/scripts/owned-files` is the one
derivation: the lock's list once a sync wrote one. Without a lock it lists the
manifest's owned entries as git tracks them only in the skeleton itself, as
`.github/scripts/is-skeleton` reads it off the origin remote, where every
tracked file in an owned directory is the skeleton's. Anywhere else without a
lock — a template copy before its first sync — it refuses with exit 3 and
lists nothing: an owned entry is a whole directory (`.github/scripts/`,
`.githooks/`, `.claude/bin/`), a project's own script there would be counted
as the skeleton's, and no shipped file names the skeleton's apart from it (a
copy's root commit is not one: a downloaded or squashed copy's holds the
project's files too). So `ruff-check` and `pipefail-pipes` print a `skip`
line and pass there, checking nothing, until the first sync writes the lock;
a fork of the skeleton under another origin is read as a project and skips
the same way. `owned-files --manifest` is unchanged everywhere: docs-check
reads the manifest's entries on purpose, and only where a lock exists.

## What a sync says

Beyond the files it refuses or lists for a hand diff, a sync names what it
would otherwise leave to be found later.

**An `AGENTS.md` over a byte budget.** The budgets `docs-check` holds
(`docs/instructions.md` § Who reads `AGENTS.md`, and why it stays lean) arrive
with the sync, so it measures the file it wrote and says when the bytes outside
the markers — § Project and any tail, together — pass `OUTSIDE_MAX`, or the
whole file passes `ROOT_MAX`; `--preview` says it before writing for an
`AGENTS.md` that already holds the markers (one without them gets the template
appended, measured once written). It reads both
numbers from `.skeleton/render_docs.py --defaults`, the one owner of the
subtraction (`OUTSIDE_MAX` is `ROOT_MAX - BLOCK_MAX`; never a sed on `docs-check`'s
literals, which an expression would silently blind); no `project.json` block raises them
(`docs/project-json.md` § The `AGENTS.md`
ceilings). The sync still writes:
the next `make harness` fails, naming the budget and the fix.

**A project's own file on a skeleton-only path.** A path the skeleton keeps for
itself (its decision history) is never synced. A project file at that path
whose bytes match no version the skeleton shipped is the project's, kept, and
said once as such.

**A local edit it reverted.** An owned file or the `AGENTS.md` block changed
here is put back, and the sync says so — `discarded a local edit to <path>`,
or `restored a file deleted here: <path>`. For an edit it prints a bash command
diffing the skeleton's copy at the commit `.skeleton/lock` names against the
project's as it stood before the sync, so what it shows is the local edit
alone; when the skeleton checkout lacks that commit, and always for the
`AGENTS.md` block of a project with modules (the lock keeps no copy of the
block it composed), it falls back to the `git diff` from the commit the sync
started on, labelled as mixed with the skeleton's own change since. A mode changed here is echoed after that diff,
which compares content only. A file of the project's own at an owned path is
not an edit: the sync refuses it (§ The project's own file at an owned path),
and under `--replace-owned` names each `replaced the project's own <path> with
the skeleton's copy (--replace-owned)`, with the same command. These notices
print first, before the `is on skeleton <sha>` line and the listing of the
paths the sync changed. A rendered output edited by hand is put back with no notice, and shows only
in the `git status` the sync prints: naming it would mean running the
project's own renderer, which the sync never runs.
Nothing stops such an edit being committed — `.skeleton/sync --check`, which
`make harness` and CI's harness job run, fails on it only when it next runs —
so put the change in `project.json`. Not named: an edit the skeleton now ships itself, and a difference of line endings
alone (`core.autocrlf`) — for these notices only, since `--check` still
compares bytes (§ The bounds).

**A field § Project lacks.** § Project is the project's and the sync never
writes it. When the skeleton's own § Project gains a field — a `- **Name**`
bullet, a `###` subsection, a table — the sync lists the skeleton's line for
each one the project's § Project lacks, matched by name and never by value
(`.github/scripts/project-fields`, whose header is the rule). Only a field new
since the commit `.skeleton/lock` names is listed, so one the project removed
on purpose is not raised on every sync; with no lock, or a lock commit the
skeleton checkout does not hold, every missing field is.
A field kept under another name counts as missing: rename the line to the
skeleton's field name.

## Modules

A skeleton that ships `.skeleton/features` lets a project turn modules off: the
Codex reviews, the lots, Maestro, and the rest of `.skeleton/catalogue.json`.
Core is never asked. A skeleton without that file syncs exactly as before
modules existed: no question, no withheld file, no lock entry.

**The selection lives in `project.json`'s `features` key**, `{"<slug>": {"on":
true|false, "rev": <n>}}`, the modules the project has answered. A module it does
not name is unanswered, and an absent key means none is answered. An empty
`"features": {}` is refused: it names no module, and "none" is the absent key.
It is written by the sync, never by hand: `--features-from <answers.json>` merges an answers file into it through
`features apply`, staged like the seed's replacement and written with the rest. An
answers file is `{"<slug>": true|false, …}`, one key per catalogue module, never
`core`. The `/skeleton-sync` skill asks the questions and writes it.

**A module with no answer refuses the sync.** A module the project never
answered (`new`), or answered at an older `rev` than the catalogue's (`changed`),
stops a sync without `--features-from` before anything is written. The refusal
prints the questions (`features questions --format text`) and the answers file's
shape. An absent `features` key means every module is new, and so does a
module added to the catalogue after the project answered: the block that
named every older module stays valid, and the sync stops on the new one.
With no lock the pre-fill ignores weak presence, because a template copy holds
every module's files, and a `json-key` signal (a `release_tags` block
in `.skeleton/project.json`) while that file is bytes the skeleton shipped, because a
template copy holds the skeleton's own file (the project's own file keeps its
signal; a copy running `features` on itself cannot tell what was shipped and keeps the signal): a stored answer and the other strong signals count with or without a lock,
and the rest get the catalogue's default.

**A `release_tags` block refuses the config while `release-tags` is answered off.** The block renders a call to `.github/scripts/ci-tag` and a `tag verdict` job into `gate.yml`, and that job fails on every tag in both modes (in the tags-only mode nothing else gates); the off answer withholds the script. `.skeleton/render` refuses the pair, so `make skeleton-render`, the sync and its `--preview`, `features apply` (which still validates the config without its `features` key and judges only this rule on the merged config) and `sync --check` all say so, and the sync writes nothing. The sync passes `--defer-module-answers` to `render migrate` only when it has `--features-from` answers to apply; the standalone `render migrate` stays strict. The two ways out: answer the module on (`--features-from`), or remove the `release_tags` block and render again. A module never answered, and no `features` key (or a null one), stay valid: only `release_tags` renders a call into a module's own files.

**Each module stands alone.** `requires` is still a field of the catalogue, and
today none declares one: every module is usable
with every other module off, and what its text names of another is worded to
read right when that one is off. The review gate they share, `docs/review-gate.md`,
belongs to no module and always ships. A module's default is its card's
`recommande`: `oss-audit` and `artifact-port` are on by default, which only
pre-fills a module a project has not answered; an answer already stored, off
included, is never changed. The `previews` module is gone (it moved to Maestro): `features` refuses a stale `previews` answer by name and `.skeleton/render` a
stale `preview` block, each with the hand edit (a `features` block written while the module was in the
catalogue holds a `previews` answer even when it was off, so **every project that answered the catalogue meets
this refusal once**, and every synced project meets the `--retire previews` one), and the retirement group `previews` removes its files
(the skeleton decision 2026-11-25-previews-removed).

**What an unanswered module costs until a sync answers it.** It reads off
wherever the project's own tools read the selection (`selected`, `withheld`,
`suites`, `rules-off`: the Make targets, the harness filtering, docs-check, lot,
agents_eval), so it looks like an explicit off there. A module answered on
that requires an unanswered one passes `check` while the selection holds the
requirement off: a valid but pending state only a sync resolves, and the sync
always stops on the question first. A dependency between two answered modules
stays refused. An unknown module, `core`, a malformed entry and a `rev` ahead of
the catalogue stay refused too, so a module removed from the catalogue still
breaks the projects that answered it.

**Every existing project answers the `debate` module on its next sync.** A module added to the catalogue is `new` for every project that answered the older ones, so the sync stops until it is answered; the pre-filled answer is off (`default` and `recommande` are false), on only when the project already holds the skill's directory and has a lock. A project that already carries its own copy of the skill (written by hand before the module existed) hits the owned-content refusal for any file that differs from the skeleton's, and answering off is refused while it holds files under `.claude/skills/debate/` or `.claude/agents/debate-*.md` it edited: reconcile them first (keep the skeleton's, or `--retire module-debate` once they match). The skill's tests and `coverage_floor.py` are skeleton-only: never shipped, and removed from a project by the skeleton-only preflight only when their bytes match a version in the skeleton's history. The skeleton squashes, so the copies an adopting project holds from the skill's earlier home (for instance `tests/support.py`, `test_fourth_packets.py` and `test_review_fixes.py` at that tip) match no version here and are kept: such a project should delete them, and drop any Makefile target that ran them. The module requires nothing: with the codex module off or the CLI absent the skill runs Claude-only at `low` and `medium` and refuses `high` and `max` (the module's card says so).

**An off module's other files still ship.** Only its active files are withheld.
The scripts nothing always-on loads are active: `agents-eval`'s launcher, package and
scenarios, `lots`' `.claude/bin/lot`, `terraform`'s `.claude/bin/tf-apply` and `maestro`'s `.github/agent-migration-renumber`, which only Maestro's publisher runs (`agent-write-boundary` and `agent-migration-check` stay shipped: `spec-audit` and `spec-check` read the migration config (`migration_dirs()`) only when the audited commit has `maestro` on, but a checkout with `maestro` off can audit an older commit where it was on), and its `.github/scripts/maestro-config-check` with `.skeleton/maestro/schema.json`, which only a Maestro project's `make harness` runs (`spec-audit` then validates no integrator path and fails with a message naming the checker when it meets a non-empty `epic.integrator_paths` without it, e.g. `--ref` on an older commit where the module was on). `.skeleton/maestro/codes.json` and `.skeleton/maestro/SOURCE`, read only by skeleton suites, are skeleton-only and never ship under either selection; a clean copy a project holds goes with the old-lock walk, an edited one stays. A project
that already holds one for an off module is refused once until `--retire module-<slug>`,
and refused outright when it edited one; the empty `.claude/bin/agents_eval/` and `.skeleton/eval/` directories can remain (git ignores them). The hooks of `codex` and `guards` stay shipped:
`settings-merge` removes a registration only when it is a clean copy, so an edited one would
point at a deleted hook. A doc no on module needs is active too: `docs/codex.md`, `docs/agents-eval.md` and `docs/release-tags.md`, whose citations all sit in files that run only with their module on or in pointers the docs check skips. The four others stay shipped: `docs/lots.md` and `docs/agent-loop.md`, which `/specify` reads, `docs/terraform.md`, which the GitHub path rule cites, and `docs/secret-dump-guard.md`, which the always-on guard rules cite. A project that already holds one of the three for an off module is refused once until `--retire module-<slug>`, like a script. Shared helpers stay too. What stays is copied as before, and the sync
says how many distinct owned and seeded files are listed for each off module (a merged file is the
project's, with the skeleton's part merged in) (`Module <slug> is off. <n> files listed for
this module still ship. Sync withholds only paths listed as active.`), as `--preview` does
with `would still ship`, so delivered is never read as installed.

`features sizes [<slug>]` prints, for each module, its active and dormant files and lines and
its share of `AGENTS.md`, so the cost of turning one on is read, not guessed.

**What "off" does**, and nothing else:

- **The `AGENTS.md` block** is composed by `.skeleton/agents-block` for the on
  modules: an off module's regions go, a heading among them keeps one stub line
  pointing here, and every module marker is stripped. The first sync's § Project
  template is composed the same way, and `.github/scripts/project-fields` is
  told the off modules, so a field of theirs is never listed as missing.
- **The settings**: settings-merge gets `--features`, adds what the on modules
  need, and removes a clean copy of an off module's allow entry or hook,
  printing each one.
- **An off module's active owned files** (its skills, agents, path rules and GitHub workflows,
  the catalogue's `active` list) are withheld: never copied, never locked. Its
  other files ship as before, dormant, and a seeded or merged file is never
  withheld, deleted or required to be deleted.
- **An owned doc carrying a module line tag** is composed by `features compose-doc` before it is
  stamped, so a withheld doc's row in the docs index disappears with it, and the docs check
  skips a backticked doc that is missing and withheld (in a composed tree only).

**Turning a module off retires its active files the project still holds**, by
the flag `--retire module-<slug>`, asked once per module:

- a file the lock proves unchanged is deleted with the flag, and refused without
  it, nothing written;
- a file with no lock entry that holds the bytes of a skeleton commit (a
  template copy) is deleted the same way;
- a file edited here refuses the off, flag or not, naming the file: move the
  edit out, put the skeleton's copy back, or keep the module on;
- a project's own file under an active path refuses the off the same way:
  move it out of that path, or keep the module on. `--check` reads the
  project's files there too, so a sync that left one would leave a check it
  could never clear.

`--retire module-<slug>` naming a module that is not off is refused.

**`--preview`** runs the whole preflight, which writes nothing, then prints one
item a line and stops before the first write: `would write: <path>`, `would
withhold: <path> (module <slug>, present|absent here)`, `would delete: <path>`
with the module and its `--retire` given, `needs --retire module-<slug>: <path>`,
`refuses to turn off module <slug>: <path> was edited here`, `would retire:`
for a ledger group, `would remove from settings: …`, `would put back an edit:
<path>` for a stamped file edited here, `would restore: <path>` for one deleted
here, and, for the project's own file at an owned path, `would refuse: <path>`
followed by a line saying the real sync would stop there and write nothing —
`would replace the project's own: <path>` with `--replace-owned`. For each
skeleton-only file the project holds that no lock records, it prints `would
delete: <path> (skeleton-only, never shipped to projects)` when the real sync
removes it, or `would keep: <path> (…)` when it keeps it as the project's own
(or as unverifiable, on a shallow skeleton checkout). It exits 1
when the real sync would refuse to turn a module off, 0 otherwise, a `would
refuse:` line included: read the lines, not the status.

**The lock and `--check`.** The lock carries `<sha256 of features
selected>:- features#skeleton`. `--check` runs `features check` first, then
recomputes that stamp: a `features` key edited by hand since the sync fails it,
since the block, the settings and the withheld files still follow the old
selection. The stamp covers the selection, not the answers: an on entry deleted
by hand changes the selection and fails it, an off entry deleted by hand
changes nothing it covers, so `--check` stays green until the next sync asks
the question again. After a deleted on entry, `--check` also prints the module's
active files as present while off, with the `--retire` advice, and may report a
settings-merge line; that advice is wrong, since the next sync stops on the
question before it retires anything. `make doctor` runs `features check` and never
the stamp, so it reports neither deleted entry. An off module's active file still present fails it too, naming the
`--retire` that removes it; a dormant file of an off module never does.

**A template copy's § Project keeps the source's module tags.** Its `AGENTS.md`
is the skeleton's own, and the sync composes only the block. It never writes
§ Project, so after the sync it lists every module marker left outside the
block, with its line: delete each tag, and the whole field where its module is
off. It also lists every `<!-- template: -->` marker left there, with its line:
the field still holds the skeleton's own value, so replace it with the project's
own and delete the marker. A project whose field already holds the skeleton's value
word for word, with no marker left, gets a one-line notice naming the field (a field that
still has its marker is listed only by the marker notice). Neither is ever written over.

**A § Project field the skeleton fills in for itself does not travel with its value.** The
skeleton's own `AGENTS.md` may end such a field with `<!-- template: TEXT -->`, before its
module tag if it has one (`.skeleton/agents-block`'s header has the grammar): a fresh
project's § Project, built by `agents-block project-template` with modules and by
`agents-block fill-templates` without, gets TEXT, a placeholder, in place of the value; the
skeleton keeps its own. `project-fields` lists a missing field the same way. An existing
project's § Project is never rewritten, and a template copy keeps the marker like its module
tags. `check` refuses a marker outside a § Project field before the block.

**A change to the catalogue, the module markers or this sync** needs a green
`make catalogue-profiles` run. It syncs a fresh project for each tested
profile, one after another, and runs its harness and doctor: every module on,
the defaults, core alone, each module with what it requires, and the defaults
again synced into a template copy of the checkout, answering `--retire` for
each module they turn off, and `tags-only`: the defaults plus `release-tags`, the
project then setting `release_tags.skip_pull_requests` and rendering before its harness runs.

## The `.gitignore` block

The block is what every clone must ignore: `worktrees/`, where `make lot` copies
the env files with their credentials; `.env` and `.env.*` but `.env.example`;
Terraform state, variables and saved plans; the per-clone
`.claude/settings.local.json`, `.codegraph/` and `.codex-runs/`; `.debates/`, where
the debate skill keeps its runs; bytecode and `.DS_Store`. **`.debates/` applies to every
project, the `debate` module on or off**: no module tag composes the block, so a project
that turned the module off still ignores the folder, and `--check` holds the block and the
skeleton's own `.gitignore` equal.

Git reads a `.gitignore` top to bottom and the last matching line wins, so the
block, appended after a project's own lines, wins over every one of them. The
sync lists each negation it left above the block, and each tracked file the
block now matches — git keeps tracking it, but a new file like it would be
ignored. A project line that must win over the block — a negation un-ignoring a
file it ignores — goes below the end marker, where it is the project's call and
`--check` stays green.

## Retiring a file the skeleton used to ship

A file dropped from the manifest is deleted by the next sync only when the
project's lock records it and it still matches (the owned row of § Who owns
each file). That leaves three cases uncovered: a seeded file, never in a lock; a project with no
lock yet, a template copy that never synced; and a deletion the human should
accept by name. `.skeleton/retired`, the retirement ledger, covers them. It is
owned and read from the skeleton's commit. **This release's groups are
`agent-lane`, `pr-body-bilingual`, `gate-before-commit`, `previews` and `maestro-doc`.** `agent-lane` is
the autonomous lane's scripts, suites, workflows and seeded files, which Maestro
replaced; `pr-body-bilingual` is the eval scenario the recap format renamed, and
`gate-before-commit` the one `no-gate-on-commit` replaced when the gate moved
from every commit to once before ready; `previews` is the per-PR previews module's three workflows, render schema,
Terraform module and doc, which moved to Maestro; `maestro-doc` is the Maestro onboarding doc, whose project-facing contract moved to `docs/agent-loop.md` § Working with Maestro. A project
holding any of them meets the refusal below, which names each group it needs.
For `agent-lane`, `docs/agent-loop.md` § Upgrading a synced project is the procedure,
including what to port into Maestro's held config before deleting a seeded list. The
same sync refuses a `project.json` still at schema v1 or v2, with the hand edit that fixes it (`docs/project-json.md` § Earlier schemas, refused).

One entry a line, `#` comments and blank lines ignored:

```
<group> <kind> <path>
```

`group` is a lowercase slug (`a-z`, `0-9`, `-`) naming one retirement; `kind`
is `owned`, `rendered` or `seeded`, what the path was; `path` is repo-relative,
with no `..`, no leading `/`, no empty component, no glob and no trailing `/`,
and names a file: a directory entry holding a shipped path is refused, and a
directory is never "still here". A malformed line, a duplicate path, a path the
manifest still lists, or one the sync writes itself (the lock, the upstream copy
of the rules file) refuses the whole sync before it writes. Paths are compared
case-folded (ASCII), so `a/X` and `a/x` are one path.

- **The flag.** A project that still holds a path of a group must pass
  `--retire <group>` (repeatable); without it the sync refuses before writing,
  naming the group, the paths and the flag. A group with no path present needs
  none, and a `--retire` naming no group of the ledger is refused. `--check` takes
  no flag: it only reports presence.
- **Owned paths** are deleted by that same walk, so by the same rule: the lock
  records the path and the file still matches. With no lock, no entry for it,
  or an edit, it is kept and reported.
- **Rendered paths** are machine output by contract, and a project re-renders
  them after every `project.json` edit, so the lock's stamp is often stale. A
  rendered ledger path is deleted when it is a tracked plain file whose first
  line is the render banner (`# Generated by .skeleton/render`), locked or not;
  one without the banner was edited by hand, and is kept and reported.
- **Seeded paths** are never deleted, only reported — a stale lock that still
  lists one, under any case, included.
- **`--check` fails** while any ledger path is still present, naming it and the
  fix by kind: an owned or rendered file, delete it, or rename it if the project
  wants its own copy; a seeded file is the project's, so port whatever it holds
  that the project still needs, then delete it. That
  is what catches a lockless template copy and a leftover seeded file, which the
  sync itself cannot remove. It tests the ledger's own spelling: on a
  case-sensitive filesystem, a seeded file kept under another spelling is
  reported by the sync that kept it, and not by `--check` afterwards.

## The bounds

- **The first sync of an older project is not hands-free.** Its `Makefile`
  predates `skeleton.mk` and carries the gate machinery itself: the sync says
  so, naming the targets of its own that `skeleton.mk` now defines and the
  `PARALLEL` its gate steps make (never `test`, which `coverage` runs); the fix
  is once — delete those targets, add `include skeleton.mk`. A first sync ends
  with the steps no sync can take: `core.hooksPath`, the `Makefile`,
  § Project, `.skeleton/project.json` then `make skeleton-render` (when the
  skeleton renders outputs, and not after `--adopt-rendered`), `make doctor`. A project `CLAUDE.md` is named only when it does
  not import `@AGENTS.md`, never listed for a hand diff. Its own decision entries
  stay in the decisions doc § Project names; the skeleton's history is never
  synced: see the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md).
- **The first sync to render a hand-kept workflow refuses.** A `gate.yml` the
  project filled in by hand would be replaced by whatever `project.json`
  renders, so the sync refuses — writing nothing — unless the file already
  renders the same, was rendered before, or still holds the bytes of a skeleton
  commit. The way through is once: write the file's toolchain steps into
  `.skeleton/project.json` (an empty profile for a project that installs
  nothing), diff a render against the file, then sync again with
  `--adopt-rendered`, which needs the project's own `project.json` (a template
  copy's file the seed replaces is not one: the sync refuses, writing nothing) and
  names the file it adopted. A shallow skeleton clone
  cannot prove a file is a skeleton copy, and says so.
- **Schema v3 is one root, one runner label, one toolchain per leg.** The gate
  is one list of steps on one GitHub-hosted label (`runs_on`, but for the small jobs `gate.small_runs_on` moves); the only matrix
  is the shard split of `make all`, and every leg installs `base` and `gate`,
  plus its shard's own profile when it names one (`docs/project-json.md` § A toolchain per shard). A
  project needing another matrix, a runner per shard, a self-hosted runner, or
  a toolchain per subdirectory beyond a step's `cwd` is outside it, and the
  schema is versioned to grow. No step may set `env`, `if`, `permissions`,
  `continue-on-error`, `shell` or `working-directory`, or carry a `${{`
  expression: the renderer writes every condition itself.
- **The gate job caches nothing the project writes.** `base`, `gate` and every shard's profile are
  what `gate.yml`'s gate job runs, on a pull request's branch, which may be model-written code: a cache
  saved by one run would be restored by later runs, so those profiles refuse
  `actions/cache`, a `cache` or `cache-dependency-path` input, and an action
  known to cache by default unless the step turns it off. That last list
  (`CACHE_ON_BY_DEFAULT` in `.skeleton/render_cache.py`) is the defaults the renderer
  knows, a bound and not proof that no other action caches. The one exception
  is the renderer's own: `gate.cache` restores on every run and saves on a run of
  `main` alone (a push to `main`, and with `gate.skip_tested_tree` its nightly run; never a tag's run under `release_tags`), after that job's (with shards, that leg's) run passed
  (`docs/project-json.md` § Restoring a toolchain cache in the gate).
- **The `Makefile` and the seeded data stay the project's**, so a skeleton
  change to one arrives as a hand diff: the `PARALLEL` naming `harness-linux`
  in place of `harness` (`AGENTS.md` § Gate) is one, and the `test-changed`
  target the flake check runs (`docs/pipeline.md` § Gate) is another: until a
  project copies it from the skeleton's `Makefile` and fills it in, `make
  flake-ready` refuses, CI's `flake check` job skips with that reason, and
  `make doctor` prints a `·` line. What the skeleton needs of
  the `Makefile` is two lines, `include skeleton.mk` and a `PARALLEL`: the sync
  says which is missing. A `Makefile` carrying both differs from the skeleton's
  on every sync by design, so it is listed only when the skeleton's own
  `Makefile` changed since the commit `.skeleton/lock` names, and then as that
  change, `git diff <old>..<new> -- Makefile` in the skeleton; a project with
  no lock yet gets the whole-file comparison. A change to the rendered
  workflow does not: it arrives in the template, and the sync renders it with
  the project's config.
- **A CRLF checkout of owned files is red under `--check`.** The notices of
  § What a sync says ignore line endings; `--check` compares bytes, so a
  `core.autocrlf` checkout that rewrote an owned text file fails it.
- **An `AGENTS.md` without markers gets § Project and the block appended**,
  since the block points at § Project. A project that hand-merged the skeleton
  before moves its own values into § Project and deletes its old copy once,
  after the first sync.

## `--check` in the harness

`make harness` runs `.skeleton/sync
--check`, which fails on any edit the next sync would silently revert. In a
project it is the whole of the skeleton's part of the harness: the project check
(`PROJECT_CHECK` in `skeleton.mk`: `sync --check`, the doc-link check, `docs-check`,
`gate-partition` and the config checks), about as long as `sync --check` itself, with no
Docker.

## A harness suite reads no file the project owns

**The skeleton's own test suites run upstream only.** Every `*.test.sh`, the
fixtures and tooling only they use, and `.skeleton/harness-suites.mk` (the list of
them) are `skeleton-only` in `.skeleton/manifest`: tracked here, never shipped, never
locked. A suite reads no file a project owns that `sync --check` does not already
cover, so running it in a project proved nothing a project check does not. A
project that was synced before this change loses them at its first sync after it:
each unchanged one is deleted, one edited here is kept and named, no `--retire` is
asked, and the sync prints one line counting the removals (review that diff before
merging it). The preview and the real run also name, as `file:line: path`, every tracked file of the
project's own (a Makefile target, a workflow, a script, a doc) that still cites a path the sync removes,
in one block: nothing is refused or edited, and a reference left standing makes the check it belongs to
go red. A template copy still holds `.skeleton/harness-suites.mk` until its
first sync, so it runs every suite until then.

**A project's own suites are the supported hook.** `make harness` launches
`PROJECT_CHECK` and `HARNESS_SUITES`, which is empty in a project; the project adds
to it after the include, in its `Makefile`:

```make
include skeleton.mk
HARNESS_SUITES += "bash tests/run-all.sh"
```

One quoted shell command per entry, no `#` in the list. A project that appends one
needs Linux for it, so `make harness-linux` goes back to Docker off Linux; with the
list empty it runs the project check natively (`make -s harness-native-ok` answers
which).

Where the skeleton itself runs its suites, they test the skeleton's tools
against what the skeleton ships, never against a file the project fills in: a
seeded, rendered or merged file, or `AGENTS.md` § Project. A suite reads the
owned copy instead (`.skeleton/seeded/`, `.skeleton/templates/`), builds a
fixture of its own, passes what `sync --check` passes (the project's
`--lift`), narrows a scan of an owned directory to the files `.skeleton/lock`
names, or checks the skeleton's own shipped file
only where `.github/scripts/is-skeleton` says the tree is the skeleton. A
project's own file beside the owned ones, a suite under `.github/scripts/` or a
helper in `.githooks/`, is its own business.

`docs-check` in a project treats a documented self-test, a ledger mirror or an
enforcement file that matches a `skeleton-only` line of `.skeleton/manifest` as
absent by design, where a lock exists; any other missing path still fails.

The narrowing needs the lock. With `.skeleton/lock`, the scans of owned files
narrow to the lock's list. Without one — a template copy before its first
sync, which is supported — nothing separates the skeleton's files from the
project's inside an owned directory, so `.github/scripts/owned-files` refuses
(exit 3) outside the skeleton itself, and `skeleton-mk.test.sh`'s suite list,
`protected-branches.test.sh`'s x-bit check, `ruff-check` and `pipefail-pipes`
each skip with a printed `skip` line. Sync, or write the lock, to get those
checks back.
