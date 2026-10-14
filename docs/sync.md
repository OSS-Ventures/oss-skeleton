# The skeleton sync — reference

`AGENTS.md` § Port the skeleton into a project is the rule: the three commands,
who owns what, `project.json`, and the steps of an import. This is what
`.skeleton/sync` does underneath, what it refuses, what `--check` holds, and the
bounds it states rather than leaves to be discovered.

## Who owns each file

`.skeleton/manifest` says which kind each file is; its header is the grammar.

| Kind | On a sync | In the project |
| ---- | --------- | -------------- |
| **owned** — hooks, launchers, agents, skills, the lane's scripts and suites, the repository checks in `.github/scripts/`, `agent-resync.yml` and `close-done-issues.yml`, `skeleton.mk`, `.skeleton/` (the sync, the renderer, the templates, the merge helpers), the skeleton's docs, `docs/decisions.md` included | overwritten; deleted when the skeleton deletes it, unless it was edited here | never edited — a fix goes upstream |
| **rendered** — `gate.yml` and `agent-implement.yml` | regenerated from the owned template in `.skeleton/templates/` and the project's `.skeleton/project.json` | never edited — the change goes in `project.json`, then `make skeleton-render` |
| **merged-settings** — `.claude/settings.json` | every entry `.skeleton/required-settings.json` lists that is missing or altered is added; nothing of the project's is reordered or removed, except an entry named in `retired.allow`, which the sync prints when it removes it | the project's, beside the skeleton's required entries |
| **merged-codex** — `.codex/rules/default.rules` | the block between `# skeleton:begin` and `# skeleton:end` is replaced — the Codex form of the `Bash` entries the skeleton requires in `settings.json` — and the sync refuses when that would drop a forbidden or prompt rule put inside it | everything below the block |
| **merged-gitignore** — `.gitignore` | the block of `.skeleton/required-gitignore`, between `# oss-skeleton:gitignore:begin` and `# oss-skeleton:gitignore:end` — markers of its own, so a section of the project's between generic `skeleton:` markers stays its own — is replaced where it is; a file without one gets it appended after its last line, every line of its own left in place; an absent file becomes the block alone | every line outside the block |
| **seeded** — `Makefile`, `CLAUDE.md`, `.codex/config.toml`, `.skeleton/project.json`, the lane's data files under `.github/`, `agent-warmup.yml`, `.maestro.yml` (`docs/agent-loop.md` § An external publisher: `.maestro.yml`) | copied only when absent; listed for a hand diff when the skeleton's copy differs — `.skeleton/project.json` only while the skeleton's renderer refuses it, since a filled one differs from the skeleton's by design, and the `Makefile` as § The bounds says | the project's |
| **`AGENTS.md`** | the block between the markers is replaced | everything outside the markers |

## `project.json`

Schema v1 is the header of `.skeleton/render`: a `toolchain.profiles` object —
`base`, required, and `gate`, `implementer`, `opencode`, `referee`, each
optional, each a list of typed steps, a `run` list of shell lines or a `uses`
action pinned by SHA with its tag — and `command_permissions`, the `test`,
`build` and `lint` command prefixes the lane's models are granted.

Every role's readiness flag is derived from it — a role is `configured` when it
renders a step, the test flag is true when `test` lists a prefix — never set by
hand (`docs/agent-loop.md` § Bootstrap, per repository). A hand edit of a
rendered workflow fails `make harness`, which re-renders and compares, and the
next sync would overwrite it anyway. `.skeleton/` is in the lane's write
boundary, so the model never edits the config its own workflows are rendered
from.

## `project.json`, field by field

`.skeleton/render` refuses every key this table does not list, at every level
(`_refuse_unknown`), so it is the whole schema. Keys are JSON paths; a step is
described in its own rows below the profiles.

| Key | Type | Required | Renders into | Meaning |
| --- | ---- | -------- | ------------ | ------- |
| `version` | integer, `1` | yes | nothing | `SCHEMA_VERSION`; any other value is refused |
| `toolchain` | object | yes | — | holds `profiles` and nothing else |
| `toolchain.profiles` | object | yes | — | steps per profile; the keys are `PROFILES`, and `final` or `fallback` is refused by name (`RETIRED_PROFILES`) |
| `toolchain.profiles.base` | list of steps | yes (may be `[]`) | the toolchain of every role: `gate.yml`'s `gate` job and each `agent-implement.yml` job below | installs what every job needs, ahead of its role's own profile. In `gate.yml`'s `gate` job its steps, like `gate`'s, are skipped until the gate is filled (`ROLE_IF`, keyed by role) |
| `toolchain.profiles.gate` | list of steps | no | `gate.yml`'s `gate` job, and the final-gate jobs of `agent-implement.yml` (`final-verify-gate`, `final-verify-fallback`, `final-verify-conflict-gate`) | what `make all` needs beyond `base`. In `gate.yml` its steps are skipped until the gate is filled (`ROLE_IF`); the final-gate jobs carry no such condition, and the lane's `route` never starts them on an unfilled gate. `base` and `gate` may cache nothing (`NO_CACHE_PROFILES`). A database for the tests goes here: § A database for the gate |
| `toolchain.profiles.implementer` | list of steps | no | `agent-implement.yml`: `agent`, `agent-epic` | what the Claude implementers need beyond `base` |
| `toolchain.profiles.opencode` | list of steps | no | `agent-implement.yml`: `agent-opencode` | what the OpenCode implementer needs beyond `base` |
| `toolchain.profiles.referee` | list of steps | no | `agent-implement.yml`: `referee-c1`, `referee-c2`, `referee-c3`, `conflict-resolve` | what the referees and the conflict resolution need beyond `base` |
| `command_permissions` | object | no | `agent-implement.yml` | the command prefixes the lane's models may run |
| `command_permissions.test` | list of prefixes | no | `Bash(<prefix>:*)` in the Claude jobs' `claude_args`, `"<prefix> *": "allow"` in `agent-opencode`; a non-empty list sets `AGENT_CAN_RUN_TESTS` to `"true"` | commands that run the tests |
| `command_permissions.build` | list of prefixes | no | the same grants | commands that build |
| `command_permissions.lint` | list of prefixes | no | the same grants | commands that lint |
| a prefix | string | — | — | words of `[A-Za-z0-9._/@+:=-]` separated by single spaces, at most `MAX_PREFIX_LENGTH` characters, not starting with `-`, not repeated within a kind (`prefix_problem`) |
| a run step: `run` | list of strings | yes | a `run: \|` block scalar | the shell lines, one per element; the first is non-empty and does not start with a space |
| a run step: `cwd` | relative path | no | `working-directory:` | segments of `[A-Za-z0-9._-]`, never `.` or `..` |
| a uses step: `uses` | `owner/repo[/path]` | yes | `uses: <uses>@<sha> # <tag>` | a repository action; never `./` or `docker://` |
| a uses step: `sha` | 40 lowercase hex | yes | the pin after `@` | the commit the action is pinned to (`SHA_RE`); how to get one is below |
| a uses step: `tag` | string | yes | the `# <tag>` comment | the tag that `sha` is, for `make check-actions` to resolve (`TAG_RE`) |
| a uses step: `with` | object of strings | no | `with:`, keys sorted | the action's inputs; keys match `WITH_KEY_RE`, no two differing only by letter case |
| a step: `name` | non-empty string | no | `name:` | either kind of step |

A step is a run step or a uses step, never both, and `RUN_STEP_KEYS` and
`USES_STEP_KEYS` are the only keys either accepts. `FORBIDDEN_STEP_KEYS` (`env`,
`if`, `permissions`, `continue-on-error`, `shell`, `working-directory`) are
refused by name. Every string goes through `check_text`: no `${{`, no
`oss-skeleton:insert`, no control character (a tab included), no line or
paragraph separator, byte-order mark, lone surrogate or other character YAML
cannot print. In `base` and `gate`, an action that caches by default
(`CACHE_ON_BY_DEFAULT`: `actions/setup-go`, `astral-sh/setup-uv`, and
`actions/setup-node` from v5) is refused unless the step sets its cache input
to `"false"`.

A role's toolchain flag (`AGENT_TOOLCHAIN`) is `"configured"` when `base` plus
its profile render at least one step, and `"placeholder"` otherwise (§
`project.json`).

### Getting a `uses` SHA

`sha` is the commit the tag points at. Either command prints it:

```bash
gh api repos/<owner>/<repo>/commits/<tag> --jq .sha
git ls-remote https://github.com/<owner>/<repo> 'refs/tags/<tag>' 'refs/tags/<tag>^{}'
```

`ls-remote` prints one line for a lightweight tag, and that is the commit. For
an annotated tag it prints two: the tag object, then a `^{}` line, and the
`^{}` line is the commit. Pinning the first of the two is the usual mistake.
`gh api` peels the tag itself and prints the commit in both cases. Both were
run against a lightweight tag (`actions/checkout`'s `v4`) and an annotated one
(`git/git`'s `v2.45.0`), and each answered as described.

Once rendered, `make check-actions` (`.github/scripts/verify-action-pins.sh`)
checks the pin against its `# <tag>` comment: the `uses` must end in a full
SHA, and the tag is looked up as a tag, peeled to its commit, and compared with
the SHA. The lookup needs `gh` logged in; without it the script says it skipped
the tag check, and CI passes `--require-resolution` so that is a failure there.

### What `make skeleton-render` writes

It rewrites `.github/workflows/gate.yml` and
`.github/workflows/agent-implement.yml` in full, from the templates in
`.skeleton/templates/` and this file. A hand edit of either is lost the next
time it runs, and fails `make harness` until then. The change goes in
`project.json`, followed by `make skeleton-render`, and the two files are
committed with it.

## A database for the gate

Tests that need a database have no `services:` block to lean on: the schema
(`.skeleton/render`'s header) holds `toolchain.profiles` and
`command_permissions` and refuses every other key, and a step is a `run` or a
pinned `uses` and nothing else, so a job-level `services:` cannot be rendered.
The supported way is a `run` step in the `gate` profile that starts the
database in a container. `gate.yml`'s gate job renders `base` then `gate`, and
so does every leg of the lane's final gate (`ROLE_PROFILES["final"]` in the
renderer), so the database exists in both without a second copy.

The step starts the container on a pinned image, waits for it with a bounded
retry loop that fails the step on timeout, and exports the URL the tests read
through `$GITHUB_ENV`. Postgres here; the project picks its own database,
image and exact version:

```json
{"name": "Start Postgres", "run": [
  "docker run -d --name gate-db -e POSTGRES_PASSWORD=throwaway -e POSTGRES_DB=app_test -p 127.0.0.1:5432:5432 postgres:16.4@sha256:<digest>",
  "for attempt in $(seq 1 30); do",
  "  if docker exec gate-db pg_isready -h 127.0.0.1 -U postgres -d app_test; then",
  "    echo \"DATABASE_URL=postgres://postgres:throwaway@127.0.0.1:5432/app_test\" >> \"$GITHUB_ENV\"",
  "    exit 0",
  "  fi",
  "  sleep 2",
  "done",
  "docker logs gate-db",
  "echo \"Postgres did not accept connections within 60 seconds\" >&2",
  "exit 1"
]}
```

- **Pin the image by digest**, `docker buildx imagetools inspect <image>:<tag>`
  printing it: a tag, even an exact version, is whatever the registry serves
  next, and a rebuilt image changes the gate under a project that touched
  nothing. The tag stays beside the digest for the reader.
- **Probe over TCP** (`-h 127.0.0.1`): the image's entrypoint first runs a
  temporary server on the unix socket only while it creates the database, so a
  socket probe can answer before the real server is up.
- **The password is a throwaway**: the container lives for one job and listens
  on loopback only, so it protects nothing. A real secret never goes in
  `project.json`, which is committed and rendered into the workflow.
- **The loop is bounded** (30 attempts of 2 seconds here) and ends in a
  non-zero exit; an unbounded wait turns a database that never starts into a
  job that hangs until the runner's timeout.
- **Name the variable your config module reads** (`AGENTS.md` § Conventions:
  one typed config module) instead of `DATABASE_URL` where it differs.
- In `gate.yml`'s gate job the renderer puts the readiness `if:` on the step,
  so it runs only once the gate is filled (`make gate-ready`). The final
  gate's legs carry no such `if:`; the lane's `route` refuses to start on an
  unfilled gate, so they never meet one.
- **If the implementers' tests need the database too**, put the step in `base`
  instead of `gate`, never in both: both render into the gate job, and the
  second `docker run` fails on the container name and the port
  (`docs/agent-loop.md` § No database in the implementers).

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
  first.

A seeded file the project keeps as a symlink is left alone and listed; a symlink
on the path of `project.json` or of a merged file is refused, written or not,
because `--check` refuses to judge a file outside the repository. A
skeleton-deleted file is removed only when it is tracked here and still holds
the skeleton's bytes.

## The lock and `--check`

The sync writes `.skeleton/lock`: the skeleton commit, and per owned file and
rendered output its hash and executable bit, plus a hash of the block — and
keeps the skeleton's own Codex rules, locked, at
`.skeleton/upstream/.codex/rules/default.rules`.

`make harness` runs `.skeleton/sync --check`, which fails on any of these
changed here — the edit the next sync would silently revert:

- an owned file or the `AGENTS.md` block edited;
- a rendered output that is not what `project.json` renders, or whose mode
  changed;
- `.claude/settings.json` missing or altering a required entry, or setting
  `disableAllHooks`;
- the Codex block differing from the upstream copy;
- the `.gitignore` block missing, or differing from
  `.skeleton/required-gitignore`.

Its message names the way back: `git checkout -- '<path>'` while the edit is
uncommitted, the skeleton's sync once it is committed — the sync alone for the
`AGENTS.md` block, since a checkout of the file would drop the project's own
edits too.

A template copy carries no lock, so its first sync is what turns the owned-file
check on; the generated files are checked from the first copy.

## What a sync says

Beyond the files it refuses or lists for a hand diff, a sync names two things
it would otherwise do silently.

**A local edit it reverted.** An owned file or the `AGENTS.md` block changed
here is put back, and the sync says so — `discarded a local edit to <path>`,
or `restored a file deleted here: <path>`. For an edit it prints a bash command
diffing the skeleton's copy at the commit `.skeleton/lock` names against the
project's as it stood before the sync, so what it shows is the local edit
alone; when the skeleton checkout lacks that commit, it falls back to the
`git diff` from the commit the sync started on, labelled as mixed with the
skeleton's own change since. A mode changed here is echoed after that diff,
which compares content only. On a first sync, with no lock, an owned file
holding no skeleton commit's bytes — CRs stripped or not — is named the same
way. A rendered output edited by hand is put back with no notice, and shows only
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

## The `.gitignore` block

The block is what every clone must ignore: `worktrees/`, where `make lot` copies
the env files with their credentials; `.env` and `.env.*` but `.env.example`;
Terraform state, variables and saved plans; the per-clone
`.claude/settings.local.json`, `.codegraph/` and `.codex-runs/`; bytecode and
`.DS_Store`.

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
owned, read from the skeleton's commit, and ships with only a header comment
until a release retires something.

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
- **Owned and rendered paths** are deleted by that same walk, so by the same
  rule: the lock records the path and the file still matches. With no lock, no
  entry for it, or an edit, it is kept and reported.
- **Seeded paths** are never deleted, only reported — a stale lock that still
  lists one, under any case, included.
- **`--check` fails** while any ledger path is still present, naming it and the
  fix: delete it, or rename it if the project wants to keep its own copy. That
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
  not import `@AGENTS.md`, never listed for a hand diff. Its own entries in
  `docs/decisions.md`, now skeleton-owned, move to the decisions doc § Project
  names.
- **The first sync to render a hand-kept workflow refuses.** A `gate.yml` or
  `agent-implement.yml` the project filled in by hand would be replaced by
  whatever `project.json` renders, so the sync refuses — writing nothing —
  unless the file already renders the same, was rendered before, or still holds
  the bytes of a skeleton commit. The way through is once: write the file's
  toolchain steps and grants into `.skeleton/project.json` (an empty profile
  for a project that installs nothing), diff a render against the file, then
  sync again with `--adopt-rendered`, which needs the project's own
  `project.json` and names each file it adopted. A shallow skeleton clone
  cannot prove a file is a skeleton copy, and says so.
- **Schema v1 is one runner, one root, no matrix.** Each role is one list of
  steps on `ubuntu-latest`; a project needing a build matrix, several runners
  or a toolchain per subdirectory beyond a step's `cwd` is outside it, and the
  schema is versioned to grow. No step may set `env`, `if`, `permissions`,
  `continue-on-error`, `shell` or `working-directory`, or carry a `${{`
  expression: the renderer writes every condition itself.
- **The gate jobs cache nothing.** `base` and `gate` are what every leg of the
  final gate runs around model-written code, and a cache saved in a leg would
  be restored by later runs, so those profiles refuse `actions/cache`, a
  `cache` or `cache-dependency-path` input, and an action known to cache by
  default unless the step turns it off. That last list (`CACHE_ON_BY_DEFAULT`
  in `.skeleton/render`) is the defaults the renderer knows, a bound and not
  proof that no other action caches. `gate.yml`'s gate job renders the same two
  profiles, so it does not cache either.
- **The `Makefile` and the seeded data stay the project's**, so a skeleton
  change to one arrives as a hand diff: the `PARALLEL` naming `harness-linux`
  in place of `harness` (`AGENTS.md` § Gate) is one. What the skeleton needs of
  the `Makefile` is two lines, `include skeleton.mk` and a `PARALLEL`: the sync
  says which is missing. A `Makefile` carrying both differs from the skeleton's
  on every sync by design, so it is listed only when the skeleton's own
  `Makefile` changed since the commit `.skeleton/lock` names, and then as that
  change, `git diff <old>..<new> -- Makefile` in the skeleton; a project with
  no lock yet gets the whole-file comparison. Changes to the lane's job graph
  do not: they arrive in the templates, and the sync renders them with the
  project's config (`docs/agent-loop.md` § Upgrading a synced project). The
  lane's GitHub App and its environment are still set up once, by a human
  (`docs/agent-loop.md` § The GitHub App).
- **A CRLF checkout of owned files is red under `--check`.** The notices of
  § What a sync says ignore line endings; `--check` compares bytes, so a
  `core.autocrlf` checkout that rewrote an owned text file fails it.
- **An `AGENTS.md` without markers gets § Project and the block appended**,
  since the block points at § Project. A project that hand-merged the skeleton
  before moves its own values into § Project and deletes its old copy once,
  after the first sync.
