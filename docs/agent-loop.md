# The autonomous agent loop — Maestro

One `maestro:go` issue becomes one pull request, built and opened by Maestro
(`OSS-Ventures/oss-maestro`) and never merged by it. A project adopts Maestro
with one file, `.maestro.yml`; onboarding is `docs/maestro.md`, and this doc is
what the skeleton reads from that file and checks about it. The skeleton used to
ship its own CI lane for the `agent:go` label: § Upgrading a synced project
retires it, § What the retirement gave up lists what went with it.

## `.maestro.yml` is the one source of the path lists

A project keeps each list once, in `.maestro.yml`; the checks hold the file to
what Maestro and the write boundary need, with no second copy to compare.

| Key | Read by |
| --- | ------- |
| `write_paths` | `.github/agent-write-boundary`, for `/specify` and `make spec-check`; `maestro-config-check` (non-empty, every glob valid); `make doctor` (empty is a `✗`); Maestro, which refuses an empty list |
| `deny_paths` | the boundary, unioned with its built-in core; `maestro-config-check`, which requires every core name in it; Maestro, which knows only this list |
| `epic.integrator_paths` | `.github/scripts/spec-audit`, read from `HEAD`; `maestro-config-check`; `make doctor` (empty is a `·`); Maestro |
| `add_only_paths` | `maestro-config-check`, which holds it to the directories `.github/agent-migrations` configures; Maestro |
| `publish_checks` | `maestro-config-check` (the renumber, then the check, in that order, at most four); Maestro, which runs them |
| `ui_paths` | `make doctor` (empty is a `·`); Maestro's mount check |

`.github/scripts/maestro-config-check` runs in `make harness` and prints every
problem at once with its fix; its header lists the checks. It skips, with one
line, when there is no `.maestro.yml` or when `project` is still a `<…>`
placeholder: the file is seeded into every synced project, and checking the
unfilled template would turn a fresh sync's harness red. A project that does not
use Maestro leaves the template as it is, since a seeded file is copied again
by any sync it is absent from. Maestro refuses unknown keys, so no key of the
skeleton's own can be added; the schema is oss-maestro's `internal/config`, which
the template follows.

## The write boundary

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
  refs whatever is configured. The scripts' headers have the exit codes.

The bound: the number is checked against the default branch as it is when the
run publishes, so two runs that both publish before either merges carry the same
number; a checksum file makes the second to merge conflict, and without one only
the human merging catches it.

## Epic mode

An epic is an issue with GitHub sub-issues, or one titled `epic:` with a
`## Tasks` checklist of `#n` lines; each lot is its own issue. With
`epic.enabled` true, Maestro builds the ready lots in waves as one pull request,
and builds an epic as a single issue otherwise; which lots, how it attributes
paths and what its integration step does are `docs/maestro.md`'s to say. What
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
  naming the fix.
- **The epic's own body** carries a non-empty `## Completeness check` and a
  `## Tasks` list Maestro can read in full (`make spec-check`, below). It carries
  no `## Reproduction`: Maestro refuses an epic whose body has one, since it
  belongs on the lot that fixes the bug.

## Closing the issue

On a Maestro pull request the closing lines are Maestro's. GitHub closes only the
first issue of a `Closes #1, #2` list and never a parent when its sub-issues
close, so `.github/workflows/close-done-issues.yml` finishes what the keywords
leave, on every merge into the default branch and every issue close. On a
Maestro pull request it is a second, idempotent closer; its value is a human
pull request's `Closes` list and an epic finished by hand.

### After the merge

`.github/agent-close-done-issues` does the work, holding the job token alone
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

## Looking at a filed issue

`make spec-check issue=<n>` runs the filing audit of the `specify` skill on an
issue already filed, before labelling it or after a hand edit; it is read-only.
An epic has every open lot it names audited in one `spec-audit` call, so cross-lot
overlap is seen (a closed lot is skipped, as Maestro skips it, though the epic's
structural checks still read every task); any other issue is audited as a single lot, and the boundary
above is run over its owned paths. It reads `.maestro.yml` at `HEAD`, so run it
from the default branch as Maestro will build it, or pass `ref=<commit>` to read
another commit's tree and `.maestro.yml`. Every refusal line is `spec-check: #<n>:
<code>: <message>`, the codes being `CODES` in `.github/agent-issue-brief`, where
each carries a kind (mechanical, semantic, human, environment) the skill routes by;
a `warning <code>` line never changes the exit code. Exit 1 is a refusal, 2 an
environment fault. `.github/scripts/issue-edit` is the one way `/specify` edits
an issue: it refuses while a run holds it, since the body is frozen at the label.

## Upgrading a synced project

A project on the skeleton's earlier lane runs the sync from a skeleton checkout,
on a clean tree (`docs/sync.md` § Retiring a file the skeleton used to ship);
this release's group is `agent-lane`.

1. **Port the lane's lists into `.maestro.yml` before deleting them.** If the
   project filled `.github/agent-allowed-paths`, `agent-denied-names` or
   `agent-integrator-paths`, copy them into `write_paths`, `deny_paths` (the
   boundary's core is already required there) and `epic.integrator_paths`.
   `make doctor` prints a `✗` for an allowed-paths or integrator-paths list that
   still holds entries while `.maestro.yml` is absent or the unfilled template, and
   a `·` once it is filled. No conversion is automatic.
2. **`../oss-skeleton/.skeleton/sync .`** refuses, writing nothing, while the
   project holds a retired path, and prints the flag it wants.
   **`… sync --retire agent-lane .`** then deletes the owned and rendered files it
   can prove unchanged (the lane's scripts and suites, `agent-resync.yml`, the
   rendered `agent-implement.yml`), migrates `.skeleton/project.json` from schema
   v1 to v2 (`docs/sync.md` § Schema v1, migrated), re-renders `gate.yml`, and
   lists the seeded leftovers: the three list files above, `agent-openrouter-models`,
   `agent-review-classes` and `agent-warmup.yml`.
3. **Delete the seeded leftovers by hand.** `make harness` stays red
   (`sync --check`) until each is gone; an edited owned file is kept and listed
   the same way.
4. **Outside the repository**, by hand: delete the lane's `agent-lane`
   environment, its GitHub App variable and secrets, the subscription-token and
   OpenRouter secrets, and the `agent:go` label; create `maestro:go` when
   onboarding (`docs/maestro.md`).
5. **Run `bash .claude/bin/docs-check`.** It names any pointer in the project's
   own files (its README, its own docs) into a section this release removed;
   rewrite each of those pointers.

## Bootstrap, per repository

The lane's per-repository setup: its GitHub App, the `agent-lane` environment,
the variables and secrets. It retired with the lane; what replaces it is
`docs/maestro.md`, and § Upgrading a synced project says what to delete.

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
`## Reproduction` — are closed on OSS-Ventures/oss-maestro `main`
(`d16ce6583650`, read on 2026-10-15; its `docs/decisions.md` entry of 2026-10-14).
Nothing here checks `.github/agent-issue-brief` against Maestro's own reading of
a brief.
