# The skeleton sync — reference

`AGENTS.md` § Port the skeleton into a project is the rule; the three commands
are in § Importing into an existing project, who owns what in § Who owns each file. This is what
`.skeleton/sync` does underneath, what it refuses, what `--check` holds, and the
bounds it states rather than leaves to be discovered.

## Who owns each file

`.skeleton/manifest` says which kind each file is; its header is the grammar.

| Kind | On a sync | In the project |
| ---- | --------- | -------------- |
| **owned** — hooks, launchers, agents, skills, the scripts `/specify` and Maestro's publisher run and their suites, the repository checks in `.github/scripts/`, `close-done-issues.yml`, the three `preview-*.yml` workflows, `terraform/modules/preview/` (`docs/previews.md`), the path rules `.claude/rules/skeleton-*.md`, `skeleton.mk`, `.skeleton/` (the sync, the renderer, the templates, the merge helpers), the skeleton's docs | overwritten; deleted when the skeleton deletes it, unless it was edited here; an active file of a module that is off is withheld (§ Modules) | never edited — a fix goes upstream. An owned directory's files overwrite a project's files of the same path; the project's other files there are left alone |
| **rendered** — `gate.yml` and `gate-on-demand.yml` | regenerated from the owned template in `.skeleton/templates/` and the project's `.skeleton/project.json` | never edited — the change goes in `project.json`, then `make skeleton-render` |
| **merged-settings** — `.claude/settings.json` | every entry `.skeleton/required-settings.json` lists that is missing or altered is added; nothing of the project's is reordered or removed, except an entry named in `retired.allow` or a clean copy of an off module's entry (§ Modules), which the sync prints when it removes it; a required `permissions.deny` entry the project lists in `.skeleton/settings-lift` is not added (§ Lifting a required deny) | the project's, beside the skeleton's required entries |
| **merged-codex** — `.codex/rules/default.rules` | the block between `# skeleton:begin` and `# skeleton:end` is replaced — the Codex form of the `Bash` entries the skeleton requires in `settings.json` — and the sync refuses when that would drop a forbidden or prompt rule put inside it | everything below the block |
| **merged-gitignore** — `.gitignore` | the block of `.skeleton/required-gitignore`, between `# oss-skeleton:gitignore:begin` and `# oss-skeleton:gitignore:end` — markers of its own, so a section of the project's between generic `skeleton:` markers stays its own — is replaced where it is; a file without one gets it appended after its last line, every line of its own left in place; an absent file becomes the block alone | every line outside the block |
| **seeded** — `Makefile`, `CLAUDE.md`, `.codex/config.toml`, `.skeleton/project.json`, `.skeleton/rules.project.tsv`, `.skeleton/settings-lift`, `.skeleton/gcloud-read-narrow` (the gcloud read forms the project removes: `docs/guards.md` § The gcloud read wrapper), `.github/agent-migrations`, `.skeleton/project-spec-check` (a no-op stub, the project's own check of a lot body: `docs/agent-loop.md` § The project's spec checker; never listed for a hand diff, being entirely the project's), `.maestro.yml` (`docs/agent-loop.md` § `.maestro.yml` is the one source of the path lists) | copied only when absent; listed for a hand diff when the skeleton's copy differs — with the lock's commit at hand, only when the skeleton's copy changed since, and then as that change (`git diff <old>..<new> -- <file>`), since a project's own edits are not news; an upstream change is announced on one sync only, the lock moving forward on it, so to see it again run that `git diff` from the previous lock's commit. With no such commit, or when `.skeleton/manifest` changed since it (a path may have become seeded with its bytes unmoved), every file is listed with the whole-file comparison. `.skeleton/project.json` is listed only while the skeleton's renderer refuses it, since a filled one differs from the skeleton's by design, and the `Makefile` as § The bounds says | the project's |
| **skeleton-only** — tracked in the skeleton, never shipped to a project; today the decision history (its decisions archive file and the one-file-per-decision directory beside it), the preview example root, the agents-eval baselines directory, the artifact-port browser workflow (`.github/workflows/artifact-port.yml`, advisory, run in the skeleton only) and the downstream-names list (`.skeleton/downstream-names`, the names `docs-check` forbids in the skeleton's tracked files, the vendored `.skeleton/maestro/` directory excepted) | never shipped, never locked, and it wins over an owned or seeded pattern that also matches. A copy the project already holds goes when its bytes match any version the skeleton shipped — the synced commit, an earlier commit touching the path, or the lock's — so a template copy made at an older commit, which has no lock, goes too; a file matching none stays and is printed as matching no version the skeleton shipped; `--preview` lists each such file as `would delete:` or `would keep:` (§ Modules). A path the retirement ledger retires as `seeded` is never deleted, whatever its bytes. After the removals the sync prints one line telling the project to check its own files for references to the removed paths (an old README linking the removed decisions file, say) | the project's own history under those paths, untouched |
| **`AGENTS.md`** | the block between the markers is replaced, composed for the modules that are on (§ Modules) | everything outside the markers |

**The `skeleton-` prefix in `.claude/rules/` is reserved for the skeleton.** The
manifest's `owned .claude/rules/skeleton-*.md` expands to the path rules the
skeleton tracks, so a project's own rule under any other name
(`.claude/rules/myproj-x.md`) is never read, replaced or removed by a sync. A
project file at a path the skeleton ships under the prefix is the skeleton's:
like any project file at an owned path, the sync refuses until it is moved
aside or `--replace-owned` overwrites it (§ The project's own file at an owned
path).

## `project.json`

Schema v3 is the header of `.skeleton/render`: a `toolchain.profiles` object —
`base`, required, and `gate`, optional, each a list of typed steps, a `run` list
of shell lines or a `uses` action pinned by SHA with its tag — and optional
keys: `runs_on` and `shards` (§ Runners and shards), the `gate` switches and
`skip_paths` (§ Cheaper pull request runs), `gate.cache` (§ Restoring a toolchain
cache in the gate), the `release_tags` block (rendered into `gate.yml`'s `push` trigger, its `tag verdict` job and its cache save condition, and with `skip_pull_requests` out of its `pull_request` trigger and its flake check job: `docs/release-tags.md`), and the `preview`, `action_pins`, `docs_check`, `delivery` and `features` blocks, validated and never rendered (§ `project.json`, field by field). Nothing else is
a key of the file. A hand edit of the rendered workflow fails `make harness`,
which re-renders and compares, and the next sync would overwrite it anyway.
`.skeleton/` is in the write boundary's deny core, so a Maestro run never edits
the config the workflow is rendered from.

### Earlier schemas, migrated

Schema v1 also carried the retired agent lane's keys: the `implementer`,
`opencode` and `referee` profiles and `command_permissions`. The renderer
refuses a v1 file (`version` 1 is the retired lane's schema) and a v2 file
(`version` 2 predates `runs_on`, `shards`, `gate`, `preview`, `action_pins`, `docs_check`, `delivery` and `release_tags`), and the sync migrates both
instead of leaving that to the project:

- **What it strips** is exactly those four keys, whatever they hold, and it sets
  `version` to 3. `base` and `gate` stay as they were; the remainder must
  validate as v3, so a malformed `base` or `gate` is refused, and a v1 `final`
  or `fallback` profile or an unknown key still is. A v2 file loses nothing:
  only `version` becomes 3.
- **A v1 or v2 file that holds `runs_on`, `shards`, `gate`, `preview`, `action_pins`, `docs_check`, `delivery` or `release_tags` is refused**, since those
  keys exist only from v3: set `version` to 3 by hand to use them.
- **It is shown, never silent.** The rewrite is a generated write like the
  merged settings: it is made before the first write, refused through a symlink,
  rolled back on a failed move, and appears in the `git status` the sync prints
  and in a report line naming each removed key (a v2 file's line says only
  the version changed). The file is re-serialised with
  two-space indent, so a hand-formatted one shows a whole-file diff. The file is
  seeded, so it is never in the lock.
- **A v3 file comes back byte for byte** and prints nothing, so the migration
  runs on every sync as a no-op once the project is on v3; a v3 file that does
  not validate is refused.
- **By hand**: `.skeleton/render migrate --config .skeleton/project.json` prints
  the migrated file on stdout and the removed keys on stderr, one `removed
  <json path>` line each, and exits 2 on a file it cannot migrate.

## `project.json`, field by field

`.skeleton/render` refuses every key this table does not list, at every level
(`_refuse_unknown`), so it is the whole schema. Keys are JSON paths; a step is
described in its own rows below the profiles.

| Key | Type | Required | Renders into | Meaning |
| --- | ---- | -------- | ------------ | ------- |
| `version` | integer, `3` | yes | nothing | `SCHEMA_VERSION`; a v1 or v2 file is migrated by the sync (§ Earlier schemas, migrated), any other value is refused |
| `runs_on` | string | no | every job's `runs-on:` of `gate.yml`, but the small jobs `gate.small_runs_on` may move | one of `RUNS_ON_LABELS` (`ubuntu-latest`, `ubuntu-24.04`, `ubuntu-22.04`, `ubuntu-24.04-arm`) and nothing else: GitHub-hosted labels only, so a pull request's code never reaches a self-hosted host. Absent, `DEFAULT_RUNS_ON` (`ubuntu-latest`) |
| `shards` | list of objects | no | `gate.yml`'s `gate-shard` matrix | one matrix leg per shard, at least one and at most `MAX_SHARDS`; absent, the one `gate` job runs `make all`. § Runners and shards |
| `shards[].name` | string | yes | the leg's name and `matrix.shard` | matches `SHARD_NAME_RE`, unique among the shards |
| `shards[].targets` | list of strings | yes | the leg's `SKELETON_GATE_TARGETS` | at least one plain make target name (`TARGET_RE`), never `all`, and no target in two places, within a shard or across them |
| `shards[].profile` | string | no | that leg's toolchain, between `base` and `gate` | a key of `toolchain.profiles` other than `base` and `gate`, never a retired one; two shards may name the same. Absent, the leg installs `base` and `gate` alone, as without the key. § A toolchain per shard |
| `gate` | object | no | — | the keys below and no other; may be `{}`. Absent, `{}`, or every switch `false` and every list and object key absent or empty, `gate.yml` is what it was before the block existed, comments apart. § Cheaper pull request runs |
| `gate.cancel_superseded_pr_runs` | boolean | no, default `false` | `gate.yml`'s workflow-level `concurrency` | a newer push to a pull request cancels the run it supersedes; a push to `main` is never queued, replaced or cancelled |
| `gate.skip_draft_gate` | boolean | no, default `false` | `pull_request.types`, the job-level `if` of the `make all` job (each `gate-shard` leg) and of the `harness`, `action pins` and `flake check` jobs, and the header's sentence on what runs on a draft | a draft pull request skips `make all`, `make harness`, `action pins` and `flake check` together, and marking it ready for review runs all four |
| `gate.skip_paths` | list of globs | no, default `[]` | the `make all` job's checkout depth, its decision step, and the condition on its toolchain and final steps | a pull request whose every changed file matches a glob skips `make all`; at most `MAX_SKIP_PATHS`, each anchored and naming no protected path: § Skipping `make all` on listed paths |
| `gate.cache` | list of objects | no, default `[]` | one `actions/cache/restore` step per entry after the `make all` job's readiness step, one `actions/cache/save` step per entry after its final run | at most `MAX_CACHE_ENTRIES`; each exactly `name`, `paths` and `key`. Restored on every run, saved by a run of `main` alone (a push to `main` and, with `gate.skip_tested_tree`, its nightly run), never by a tag's run under `release_tags`, and by no run of `gate.yml` under `release_tags.skip_default_branch_push`: § Restoring a toolchain cache in the gate |
| `gate.cache[].name` | string | yes | the steps' names | matches `CACHE_NAME_RE` (`[a-z0-9][a-z0-9-]{0,29}`), unique among the entries |
| `gate.cache[].paths` | list of strings | yes | the steps' `path` | at least one, each exactly one of `CACHE_DIRS`, home cache directories only; no path in two places, within an entry or across them |
| `gate.cache[].key` | string | yes | the steps' `key` and `restore-keys` | the prefix: literal `[A-Za-z0-9._-]`, opening with a letter or digit, and the tokens `{os}`, `{shard}` (only with `shards`) and `{hash:<glob>}`; at most `MAX_CACHE_KEY_LENGTH` characters and `MAX_KEY_HASHES` hashes, and at most `MAX_EXPANDED_KEY_LENGTH` (512, what `actions/cache` accepts) once expanded at its worst, run id included; unique among the entries |
| `gate.skip_tested_tree` | boolean | no, default `false` | the `gate decision` job's push half, the `tested tree` job, a `schedule` trigger, and the `always()` condition of the `make harness`, `make all` and `action pins` jobs | a push to the default branch whose tree a pull request run already tested in full, or whose head an App check already proved, skips those jobs, and the nightly run then also saves `gate.cache`; the repository variable `SKELETON_SKIP_TESTED_TREE` says whether it skips at all, and is empty (shadow) until set by hand. Refused beside `release_tags`, whose module has no nightly run: § Skipping a tree already tested on main |
| `gate.skip_make_all_job` | boolean | no, default `false` | the `make all` job (the `gate` job, or each `gate-shard` leg) as `if: ${{ false }}` | the job stays and reports `skipped`, which a required check reads as passing, for a project that runs `make all` outside GitHub Actions. Refused beside `shards`, a non-empty `gate.skip_paths`, a non-empty `gate.cache` and `release_tags`: § Jobs a project does not run in CI |
| `gate.skip_flake_check_job` | boolean | no, default `false` | nothing: the `flake check` job is omitted | the job is not rendered at all, as it is never a required check: § Jobs a project does not run in CI |
| `gate.small_runs_on` | string | no, default absent | `runs-on:` of the `gate decision`, `action pins`, `tested tree` and (with `shards`) aggregator jobs, and a `timeout-minutes` of 10 on the last two (`gate.timeouts.action_pins` replaces the 10 for `action pins`) | exactly `ubuntu-slim`, which `runs_on` never accepts: GitHub's one-CPU runner at about a third of the price per minute, for jobs of about a minute that need only bash, git, gh, jq and python3. `make harness` (it runs `harness-linux`, which needs Docker), the `make all` job and `flake check` stay on `runs_on`. **Experimental:** the image, its 15-minute limit and its unprivileged container are read from GitHub's documentation, and the first run of a project that sets it is the one to watch. `close-done-issues.yml` is not rendered: it runs on `ubuntu-slim` in every project, whatever this key says (one `python3` and `gh` step under a 5-minute timeout, inside that runner's 15 minutes) |
| `gate.timeouts` | object | no, default absent | a `timeout-minutes` on the `make harness` job, the `make all` job (the `gate` job, or each `gate-shard` leg) and the `action pins` job | optional integer keys `harness`, `make_all` and `action_pins`, each a number of minutes from 1 to 360 (GitHub's maximum; a boolean, a float, a string or an unknown key is refused); a key left out, or no object, renders no `timeout-minutes` and the file is byte-identical to before. No default is imposed: a hung job otherwise runs for GitHub's 360 minutes, and each project chooses from its own measured run times (a timed-out job concludes failure, so the required check goes red and the tested-tree recorder records nothing). With `small_runs_on` set `action_pins` is at most 15, the slim runner's limit. The shard aggregator, `gate decision`, the recorder and `flake check` take none: the structural guard refuses one there |
| `gate.skip_when_checked_by` | object | no, default absent | the `gate decision` job's pull request half, with `checks: read` | **experimental.** a pull request head carrying a green check run of one GitHub App skips `make harness` and `make all`; exactly `app_id` and `check`, any other key refused: § Trusting a gate already run on the head |
| `gate.skip_when_checked_by.app_id` | integer | yes, with the object | the verdict's `VERDICT_APP_ID` | the GitHub App's numeric id, from 1 to 2147483647 (`MAX_APP_ID`); never a boolean, a float, a string or the app's name |
| `gate.skip_when_checked_by.check` | string | yes, with the object | the verdict's `VERDICT_APP_CHECK` | the name of the check run that app posts on a head: `CHECK_NAME_RE`, a letter or digit then letters, digits, spaces and `._/()-`, at most `MAX_CHECK_NAME_LENGTH` (100) characters, no trailing space |
| `gate.skip_when_attested` | boolean | no, default `false` | the same job, with `statuses: read` and `VERDICT_ATTEST` | **experimental.** a head carrying the status `skeleton/local-gate`, posted by a developer who can write, skips the same two jobs. Refused without `skip_draft_gate`: § Trusting a gate already run on the head |
| `gate.route_harness` | boolean | no, default `false` | a router step, `fetch-depth: 2` and the `if` of the install and run steps of the `harness` job, and a `make harness-docs` step | a change touching no harness input runs the doc checks when it changes a doc and nothing otherwise; any doubt runs the whole harness: § Routing the harness |
| `gate.harness_inputs` | list of globs | no, default `[]` | the verdict's `VERDICT_EXTRA_INPUTS`, and the classifier's reading of `project.json` | paths that count as harness inputs besides the defaults; at most `MAX_HARNESS_INPUTS` (32), the `skip_paths` grammar with protected roots accepted, no repeats; refused when none of `route_harness`, `skip_when_checked_by` and `skip_when_attested` is set: § Routing the harness |
| `toolchain` | object | yes | — | holds `profiles` and nothing else |
| `toolchain.profiles` | object | yes | — | steps per profile; the keys are `PROFILES` and the profiles shards name, and `final`, `fallback`, `implementer`, `opencode` or `referee` is refused by name (`RETIRED_PROFILES`) |
| `toolchain.profiles.base` | list of steps | yes (may be `[]`) | `gate.yml`'s `gate` job | installs what the gate needs, ahead of `gate`'s own steps. Its steps, like `gate`'s, are skipped until the gate is filled (`ROLE_IF`, keyed by role) |
| `toolchain.profiles.gate` | list of steps | no | `gate.yml`'s `gate` job | what `make all` needs beyond `base`; its steps are skipped until the gate is filled (`ROLE_IF`). `base` and `gate` may cache nothing (`NO_CACHE_PROFILES`). A database for the tests goes here: § A database for the gate |
| `toolchain.profiles.<profile>` | list of steps | only when a shard names it | the `gate-shard` legs of the shards naming it | a shard's own toolchain, named like a shard (`SHARD_NAME_RE`); the same step rules as `gate`, no cache either. One no shard names would render nowhere, so it is refused as an unknown key. § A toolchain per shard |
| a run step: `run` | list of strings | yes | a `run: \|` block scalar | the shell lines, one per element; the first is non-empty and does not start with a space |
| a run step: `cwd` | relative path | no | `working-directory:` | segments of `[A-Za-z0-9._-]`, never `.` or `..` |
| a run step: `packages_token` | `true` | no | the step's `env: GITHUB_PACKAGES_TOKEN`, and `packages: read` on the gate job | the one step that may read GitHub Packages; one step at most, run steps only: § Private packages for the gate |
| a uses step: `uses` | `owner/repo[/path]` | yes | `uses: <uses>@<sha> # <tag>` | a repository action; never `./` or `docker://` |
| a uses step: `sha` | 40 lowercase hex | yes | the pin after `@` | the commit the action is pinned to (`SHA_RE`); how to get one is below |
| a uses step: `tag` | string | yes | the `# <tag>` comment | the tag that `sha` is, for `make check-actions` to resolve (`TAG_RE`) |
| a uses step: `with` | object of strings | no | `with:`, keys sorted | the action's inputs; keys match `WITH_KEY_RE`, no two differing only by letter case |
| a step: `name` | non-empty string | no | `name:` | either kind of step |
| `preview` | object | no | nothing: read by the preview workflows from the default branch | per-PR previews; `.skeleton/render_preview.py` validates it and refuses an unknown key at every level. Its fields, bounds and the cpu/memory table are in `docs/previews.md` § The `preview` block, the one place they are written |
| `action_pins` | object | no | nothing: read by `verify-action-pins.sh` | `accepted_unverifiable`, a list (empty allowed) of `{org, accepted_by, accepted_on, reason}`: `org` a GitHub owner name, unique ignoring case; `accepted_by` and `reason` non-blank; `accepted_on` a real `YYYY-MM-DD`; any other key refused. `.skeleton/render_pins.py` is the one validator and reader; § Getting a `uses` SHA says what an entry accepts |
| `docs_check` | object | no | nothing: read by `docs-check` and `make doctor` | a signed derogation from two `AGENTS.md` budgets: `root_max` and `outside_max`, integers from `docs-check`'s defaults (32768 and 8000) up to 1048576, `outside_max` at most `root_max`; `reason` (at most 300 characters) and `accepted_by` (at most 100) non-blank, with no format character (bidi controls, zero-width characters); `accepted_on` a real `YYYY-MM-DD`. All five or no block; optional `expires_on` (a real date from `accepted_on` to at most 180 days after it; an expired one is refused like any invalid block, the defaults holding) and `remediation_owner` (non-blank, at most 100, same rule as `accepted_by`); any other key refused. `.skeleton/render_docs.py` is the one validator and reader; § Raising the `AGENTS.md` ceilings says what it accepts |
| `delivery` | object | no | nothing: read by `/specify` and `spec-check` through `render_delivery.py --limits` | the size limits of a delivery unit, every key optional: `min_implement_minutes` (default 45), `max_implement_minutes` (90), integers with `0 <= min < max <= 120`; `max_production_lines` (1000) and `max_risk_production_lines` (400), integers from 50 to 2000, the risk one at most the other. A boolean, string or float is refused, and any other key. § Sizing a delivery unit |
| `release_tags` | object | no | `gate.yml`'s `push` trigger (`tags:` from `kinds`, `branches: [main]` unless `skip_default_branch_push`), a last job `tag verdict`, a cache save a tag's run never meets, and with `skip_pull_requests` no `pull_request` trigger and no flake check job | exactly the five keys below, any other refused; `skip_pull_requests` needs `skip_default_branch_push` and is refused beside eight gate keys; refused beside `gate.skip_make_all_job` and `gate.skip_tested_tree`; validated whatever the `release-tags` answer; `.skeleton/render_tags.py` is the one validator and reader: `docs/release-tags.md` § The `release_tags` block |
| `release_tags.workflow` | string | yes | nothing: read by `ci-tag` | the workflow whose `required_jobs` make the verdict with gate.yml's `tag verdict`: `.github/workflows/<name>.yml` or `.yaml`, directly in that directory, opening with a letter or digit, at most 64 characters before the extension |
| `release_tags.kinds` | list of strings | yes | the `tags:` filters, in the order staging, preprod, production | at least one, each a kind of `KINDS`, none twice |
| `release_tags.required_jobs` | list of strings | yes | nothing: read by `ci-tag` | 1 to 64 unique job names as the jobs API reports them, each 1 to 100 characters, no space at either end, no `${{`, no control character; must hold `tag verdict` when `workflow` is `.github/workflows/gate.yml` |
| `release_tags.skip_default_branch_push` | boolean | no, default `false` | `branches: [main]` left out of the `push` trigger | a push of `main` runs nothing in `gate.yml`, which then saves no `gate.cache` |
| `release_tags.skip_pull_requests` | boolean | no, default `false` | with `true`, `gate.yml` holds `on.push.tags` alone: no `pull_request` trigger, no `flake check` job, no `concurrency`, `decide` or `tested tree`, and its harness and gate checkouts take no `fetch-depth`, so a project command that reads history on a tag sees a depth-1 checkout; the `push` comment says a tag's run is its only run; with `false` or absent, today's bytes | `true` needs `skip_default_branch_push: true`; refused beside `gate.skip_when_attested`, `skip_when_checked_by`, `route_harness`, `skip_paths`, `skip_flake_check_job`, `cancel_superseded_pr_runs`, `skip_draft_gate` and `cache`, each named with its reason. A project sets the key only by the adoption steps of `docs/release-tags.md`: the sync that renders it removes every pull request run of `gate.yml`, while a repository that still requires `make all`, `make harness` and `action pins` would leave every pull request pending, since nothing posts those checks any more |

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

### Runners and shards

`shards` splits the `make all` job into a matrix, so the targets `PARALLEL`
lists run on several runners at once. Without `shards`, `gate.yml` is what it
was before the key existed, byte for byte. With them it has:

- a `gate-shard` job, one leg per shard with `fail-fast` off, each running
  `make gate-shard` with the leg's targets in `SKELETON_GATE_TARGETS`, set
  through the step's `env` and never interpolated into the script;
- the `gate` job, still named `make all`, which `needs` `gate-shard`, runs
  under `always()` and fails unless every leg's result is `success`. It is the
  one required check (`docs/guards.md` § Branch protection), so a project
  turning shards on or off changes no protection rule.

An unfilled gate's legs skip their install and run steps and succeed, as the
single job does. The `flake check` job is not sharded: it runs once, beside
the legs, whatever `shards` says. Every leg installs both `base` and `gate`,
and a shard naming a `profile` installs that one too, between them (§ A
toolchain per shard).

The shards must be an exact partition of `PARALLEL`'s literal words: every word
in exactly one shard, and no shard holding a word `PARALLEL` lacks. The schema
checks what it can read alone (names, bounds, no repeated target); the rest is
the Makefile's, and `.github/scripts/gate-partition`, run by `make harness`,
holds the two together — it reads `PARALLEL` through `make gate-targets`, which
writes its words to the file `SKELETON_GATE_OUT` names. An aggregate target is
not expanded. `make gate-shard` itself refuses a selector that is empty, holds
`all` or a word that is not a plain target name, names a target `PARALLEL` does
not list, or repeats one, and refuses one that did not come from the
environment (the oss-skeleton decision history, OSS-Ventures/oss-skeleton docs/decisions/2026-10-15-gate-shards-as-a-matrix.md).

### A toolchain per shard

A shard whose targets need only Go, beside one that needs only Node, need not
install both. Each shard may name a `profile`, a key of `toolchain.profiles`
beside `base` and `gate`; its leg installs `base`, that profile, then `gate`,
and no other leg installs it:

```json
{"version": 3,
 "toolchain": {"profiles": {
   "base": [],
   "go": [{"name": "Set up Go", "uses": "actions/setup-go", "sha": "<40 hex>", "tag": "v5.5.0",
           "with": {"go-version": "1.23", "cache": "false"}},
          {"name": "Download Go modules", "run": ["go mod download"], "cwd": "api"}],
   "node": [{"name": "Set up Node", "uses": "actions/setup-node", "sha": "<40 hex>", "tag": "v4.4.0",
             "with": {"node-version": "22"}},
            {"name": "Install dependencies", "run": ["npm ci"], "cwd": "web"}]}},
 "shards": [{"name": "api", "targets": ["go-test", "go-lint"], "profile": "go"},
            {"name": "web", "targets": ["lint", "types", "web-test"], "profile": "node"},
            {"name": "docs", "targets": ["docs-check"]}]}
```

The matrix stays one job, its `include` exactly what it is without profiles
(each shard's name and targets, never its profile). A profile's steps render
once, after `base`, in the order shards first name them, each under the job's
condition (the readiness, and `gate.skip_paths`'s when set) and the legs that
install it: `steps.targets.outputs.filled == 'true' && (matrix.shard == 'api')`,
or `… && (matrix.shard == 'api' || matrix.shard == 'worker')` when two shards
share one. A shard naming no profile renders exactly what it rendered before
the key existed, and so does every project naming none.

- **Every rule of `gate` holds**: no `env`, `if`, `${{` or other forbidden
  key in a step, and no cache, since the legs run the pull request's code. One
  step at most, across every profile, carries `packages_token`; in a shard's
  profile it widens the `gate-shard` job as it would from `base` or `gate`, the
  job holding the grant for every leg (`permissions` cannot vary by leg), and
  the `flake check` skips as it does for any `packages_token` step.
- **A shard's profile is refused** when it is not a string, empty, `base` or
  `gate` (every leg installs those already), a retired profile, or not a key of
  `toolchain.profiles`; and a profile no shard names is an unknown key.
- **The `flake check` job installs `base` then `gate` only**, never a shard's
  profile, since it is no leg. The example above leaves both empty, so a
  `make flake-check` that re-runs Go or Node tests would find neither: such a
  project keeps that toolchain in `gate` instead, installed on every leg, or
  accepts a red flake check, which is never a required one. That is the
  trade-off: a shard's profile saves its install on the other legs and costs it
  in the flake check.
- **`make doctor` notes a job that installs nothing**: the single `make all`
  job, or a leg whose `base`, own profile and `gate` are all empty. It reads
  the legs as the renderer does (`gate_leg_steps`), as `.skeleton/sync` does
  to tell a filled `project.json` from a placeholder.
- **`workflows.test.sh` compares each leg with its own profile**: it reads the
  project's profiles and shards and checks that the steps each leg runs, read
  off their conditions, are `base`, its profile, then `gate`, `if` included,
  and that nothing else in the job reads a per-leg context, `matrix` or
  `strategy` (a step, or a job-level key but the leg's name and strategy),
  an expression ending at the first `}}` outside a single-quoted string, as GitHub
  reads it; its `include` must be the project's shards, names and targets, in
  order, and the unsharded `make all` job carries no `strategy`.

### Where a CI run's time goes

`.github/scripts/ci-timings [--setup-pattern REGEX]... [RUN_ID]` reads one
GitHub Actions run and prints where each job's time went, before a project turns
on shards, `gate.cache` or a skip switch. It only reads: every `gh` call is a
read, and it needs `gh` logged in with read access to the repository's Actions
(`GH_REPO` names another repository). With no run id it takes the newest run of
any workflow on the current branch, whatever its status, so a preview or
close-done-issues run may come before the gate: pick a specific run by passing
its id (`gh run list --workflow gate.yml --branch <branch>` lists them). A run
id is digits; outside a git work tree, or on a detached HEAD, pass one.

The header gives the run, `wall` (from the attempt's start, waits included) and
`job time`, the sum of the shown jobs' totals: runner seconds, where jobs that
overlap each count, so two 60 s jobs side by side give 120 s of job time over
about 60 s of wall. Each shown job then prints:

- **total**: its start to its end;
- **creation-to-start**: from the job's creation to its start. For a job behind
  `needs`: on two runs of the skeleton's own gate (not a GitHub guarantee),
  GitHub created a `needs` job only once its needs had finished (one was created
  1 s after the last of its needs completed), so its creation-to-start stayed at
  a couple of seconds however long those needs ran. A long figure then points to
  runner capacity, or an environment's protection rules or a job-level
  concurrency group (not measured here);
- **setup**: the steps whose name matches a setup pattern, **run**: the others;
- **other**: total minus setup minus run, the time inside the job no step
  accounts for, shown only when all three are plain numbers and the result is not
  negative.

Under each job its steps are listed slowest first. One rule gives every
duration, whole seconds: both ends present and the end not before the start
gives `<N>s`; a start with no end on an item that has not finished gives the time
since the start, written `<N>s+` (at least that, still running); a missing start,
or a missing end on a finished item, gives `n/a`; an end before the start gives
`n/a`, counted in a warning line. Missing data is never 0. A job that is skipped
is counted on a `skipped:` line and never measured, since GitHub reports
timestamps for it that run backwards; a skipped step, or one with no start, is
not listed.

A step counts as setup when its name matches, case-insensitively, one of
`^set up job$`, `^complete job$`, `^post `, `checkout`, `^set up `, `setup-`,
`cache`, `install` and `download`; each `--setup-pattern REGEX` adds one, and an
invalid regex is refused. Exit 0 is a printed report, an unfinished run included;
1 is a failed `gh` call or data of the wrong shape; 2 is a usage error.

What to read off it:

- setup dominates: § Restoring a toolchain cache in the gate;
- one leg is much longer than the others: § Runners and shards;
- a long creation-to-start: runner capacity, or an environment's protection rules or a job-level concurrency group (not measured here), not the gate and, as observed above, not `needs`;
- more parallel work than the runner has cores slows each part, so a job's run
  time can grow when its parts are made to overlap.

### Cheaper pull request runs

Every push to a pull request runs the whole gate, drafts included, and a run
the next push supersedes runs to its end. Two switches in the `gate` block cut
that, and `skip_paths` (§ Skipping `make all` on listed paths) cuts a pull
request that changes only listed files. Further keys skip work a proof already
covers (§ Skipping a tree already tested on main, § Trusting a gate already run
on the head, § Routing the harness) or turn off a job the project runs elsewhere
(§ Jobs a project does not run in CI). Each is off unless the project turns it
on, and each is rendered into `gate.yml` by `make skeleton-render`
(`.skeleton/render_gate.py` owns every shape, and `.github/scripts/workflows.test.sh` accepts exactly them, only in
a project whose `project.json` asks for them).

**`cancel_superseded_pr_runs`** renders, at the workflow's top level:

```yaml
concurrency:
  group: ${{ github.event_name == 'pull_request' && format('gate-pr-{0}', github.event.pull_request.number) || format('run-{0}', github.run_id) }}
  cancel-in-progress: ${{ github.event_name == 'pull_request' }}
```

Why it is safe for `main`: GitHub keeps at most one pending run per group and
cancels the others whatever `cancel-in-progress` says, so a group pushes to
`main` shared would drop the verdict of a push that landed while a gate ran.
Here a push's group is `run-<run id>`, unique to its run, so no other run ever
joins it: nothing on `main` is queued behind, replaced or cancelled. Only a
pull request's runs share a group, `gate-pr-<number>`, and there a newer push
cancels the run in progress, whose verdict was on a commit no longer the
head. A cancelled sharded run's aggregator still runs (`always()`) and reports
the legs as cancelled, a failure, on that superseded commit only.

**`skip_draft_gate`** renders `types: [opened, synchronize, reopened,
ready_for_review]` under `pull_request`, and one job-level `if: github.event_name
!= 'pull_request' || github.event.pull_request.draft != true` on the job that
runs `make all`, or on each `gate-shard` leg, and the same `if` on the
`harness`, `action pins` and `flake check` jobs (the last only while rendered),
and on no other job: `gate decision` and `tested tree` carry conditions of their
own.

- **`action pins` and `flake check` skip on a draft too**: neither hands anything
  to another job, so each carries the same `if` alone and runs again at
  `ready_for_review`. The residuals below hold for them as for the other two.

- **`make harness` skips with `make all`, never alone.** The `make all` job
  hands the guard suites to the harness job (`docs/pipeline.md` § Gate), so a
  harness skipped while `make all` runs would leave them unrun. Both carry one
  `if`, for one cause, and both run again at `ready_for_review`, so nothing
  goes unrun on a pull request that can merge. `.github/scripts/workflows.test.sh`
  accepts that exact `if` on the harness job only when the switch is on, and
  refuses any other `if`, a `continue-on-error` or a `needs` there, the `if`
  without the switch, and either job skipping on a draft without the other.

- **`ready_for_review` is the half that makes it safe.** A job skipped by its
  `if` reports `skipped`, which a required check reads as passing. Without that
  type, a draft marked ready with no new push would keep its skipped `make all`
  and could merge ungated; with it, marking it ready starts a run whose `make
  all` executes. A draft itself cannot merge.
  **A residual it leaves**: the draft run's passing `make all` and `make
  harness` stay on the head commit until the ready run creates its own, since
  a skipped job reads as passing, so never merge before that run's `make all`
  and `make harness` report (a fork pull request's run waits for approval),
  and never re-run a run from the draft era: a re-run keeps the draft payload
  and skips both again.
- **With both switches on, the concurrency group is split by the payload.**
  Under `cancel_superseded_pr_runs` alone a pull request's runs share
  `gate-pr-<number>`; with `skip_draft_gate` too, a run whose payload says
  draft (it skips both jobs) could start after the `ready_for_review` run and
  cancel it, leaving a required check green with nothing run. The renderer then
  appends a suffix to the number, from one expression:
  `github.event.pull_request.draft && '-draft' || github.event.action ==
  'ready_for_review' && '-ready' || ''`. A draft-payload run is in
  `gate-pr-<n>-draft`, a `ready_for_review` run in `gate-pr-<n>-ready`, every
  other pull request run in plain `gate-pr-<n>`, and a newer run of the same
  group still cancels the older. With only one switch on, the group is
  byte-for-byte what it was; job names never change; `run-<run id>` for every
  other event is unchanged.
  **The price**: a push whose payload already says ready no longer cancels a
  `ready_for_review` run in progress, so a second full run happens when that
  push lands while the first runs.
  **A residual it does not solve**: a reader that keeps only the highest
  check-run id per check name (a consumer's merge queue does; whether GitHub's
  own required-check evaluation does too is not verified here) can still read
  the `skipped` of a draft-era run that started after an earlier real run over
  that real run. It exists with `skip_draft_gate` alone too. A push to a draft
  followed seconds later by "Ready for review" is exactly the sequence that
  triggers it: mark a pull request ready only once the draft-era run of its
  last push has appeared (or finished), and never re-run a run from the draft
  era. The `land` skill waits for that run of `gate.yml` and of every other
  workflow that triggers on `pull_request` or `pull_request_target` and starts for
  every push to the base branch (`.github/scripts/pr-workflows` lists them; a
  `paths` filter, a `types` list without `synchronize`, a branch pattern outside
  plain names and `*`/`**`, and a `pull_request_target` workflow the pull request
  itself changes are not decided by it, and the skill says so).
- **The sharded aggregator** (still named `make all`, the one required check)
  runs under `always()` either way. It reads the legs' result and a draft flag,
  `${{ github.event_name == 'pull_request' && github.event.pull_request.draft
  == true }}`, the exact negation of the legs' `if`, both through `env`, and
  passes when the legs succeeded, or when they were `skipped` and the flag is
  `true`. Every other result — a failed or cancelled leg on a draft, legs
  skipped on a pull request that is no draft — fails. The legs share one `if`,
  so on a draft they are all skipped, and only there.
- **Maestro drafts pull requests** in some outcomes (`docs/maestro.md`); with
  this switch on, CI runs none of `make all`, `make harness`, `action pins` and
  `flake check` on them until they are marked ready.
  Maestro's own gate runs the same `make all` before it publishes either way.

#### Skipping `make all` on listed paths

**`skip_paths`** lists globs; when every file a pull request changes matches
one, the `make all` job (each `gate-shard` leg) skips its toolchain and its
`make all`, and reports success with a summary line naming the globs that
matched. Anything else runs the gate as before. Absent or `[]`, nothing of it
is rendered.

```json
"gate": {"skip_paths": ["docs/**", "README.md", "site/content/**/*.md"]}
```

A glob is relative to the repository root, its segments split on `/`: `**` is
a whole segment and matches any number of segments, `*` matches within one
segment and never a `/`, every other character is literal, and the glob
matches the whole path, case-sensitively. The renderer
(`.skeleton/render_gate.py`) refuses anything else: a character outside
letters, digits, `.`, `_`, `-`, `*` and `/` (so no `!` negation, class, brace,
escape or space), an absolute path, an empty, `.` or `..` segment, `**` inside
a segment or repeated, a first segment that is not literal (`*.md`, `**/x`:
every glob is anchored under a named entry), more than `MAX_SKIP_PATHS` globs,
a repeat, and any glob naming a path that always runs the gate.

**What always runs the gate, whatever the list says**, fixed in the renderer
and never configurable:

- **A push.** The decision skips on `pull_request` alone; `main` always gates.
- **A pull request whose base is not the default branch.** The verdict
  depends on the base, and changing a pull request's base (an `edited` event)
  starts no run of this workflow, so a docs-only pull request skipped against
  another branch would keep its passing check once retargeted to `main`. The
  decision compares `github.base_ref` with the repository's default branch,
  both through `env`, as exact strings; either empty or the two unequal runs
  the gate. A pull request opened against another base therefore always runs
  the full gate, and its check holds when it is retargeted to the default
  branch. The reverse is not closed (see the residual below). No `edited`
  trigger was added: it would re-run every job, the harness included, on
  every title edit.
- **A path holding a byte outside printable ASCII** (0x20 to 0x7e): a
  non-ASCII letter, a newline, any control byte. A case-insensitive file system
  folds more than ASCII, so `docs/MaKefile` spelled with the Kelvin sign
  (U+212A) lands on `docs/Makefile` there, and the protected check, which folds
  ASCII only, cannot see it. Such a path is never skippable, whatever glob it
  matches.
- **A protected path**: `.github/`, `.skeleton/`, `.maestro.yml`, and any
  `Makefile`, `GNUmakefile` or `*.mk` at any depth, matched case-insensitively.
  The renderer refuses a glob naming one, and the decision step treats a
  changed file there as unlisted, so a pull request that edits `skip_paths`
  itself (`project.json` and the re-rendered `gate.yml`) runs the gate.
- **`make harness`, `action pins` and the flake check.** Only the `make all`
  job decides; the harness job's allowlist and the hand-off to it are unchanged.
- **Anything the decision cannot prove.** The decision step runs right after
  the checkout, before any of the pull request's code. It lists the changed
  files itself, from `git diff` of the merge commit against its first parent,
  renames split into both paths and names NUL-separated, never from the event;
  the event name, the base, the default branch and the globs reach it through
  its `env`. The job's other
  steps are skipped only on an output of exactly `skip=true`. An empty diff, a
  checkout that is not a merge commit with both parents fetched, a failed `git`
  or no usable glob writes `skip=false`.

It assumes what GitHub does on a `pull_request` run: the checkout is the merge
commit, its first parent the base branch's tip and its second the pull
request's head. The checkout fetches depth 2 for it, and the decision checks
both parents are there before it reads the diff. A rename counts as both of its
paths, so moving a file from `src/` into `docs/` runs the gate.

- **A skipped `make all` reads as passing**, the same trust as
  `skip_draft_gate`: the check passes on a commit whose every changed file is
  listed. A later push that adds an unlisted path is a `synchronize` event, and
  its run executes `make all`.
  **A residual it leaves**: the passing check stays on the commit it ran for
  until the next run reports, so never merge before the latest push's `make
  all` reports. The base rule narrows retargeting, it does not close it: the
  check belongs to the head commit, and a base change starts no run. **The
  dangerous case is a retarget away from the default branch**: a pull request
  branched from `main` that changes only listed paths is skipped against
  `main`; retargeted to `release`, it now carries every commit of `main` that
  `release` lacks, code included, with the skipped check still passing. A
  protected branch other than the default that requires `make all` must
  therefore not take a pull request that was opened against another base
  without a new push or a re-run. (The way back, to the default branch, is
  harmless: the diff is the one the skip was granted for.) And a glob is a claim: a file the gate reads (a doc a test
  parses, a config kept under `docs/`) does not belong in the list.
- **With shards**, every leg makes the same decision on the same merge commit,
  so all skip or all run, and the aggregator sees `success` either way.

#### Skipping a tree already tested on main

**`skip_tested_tree`** lets the push that merges a pull request skip the run
that would only repeat the pull request's own: the merge produced the very git
tree the pull request's run already tested. It renders two jobs and a trigger,
and gives the `make harness`, `make all` and `action pins` jobs a second
reading of the decision (`.github/scripts/tested-tree` is the logic, and
`.github/scripts/tested-tree.test.sh` its suite):

- **On a pull request, `tested tree` records.** The job, never a required check
  (`continue-on-error: true`), uploads an artifact `gate-tested-<tree>-a<0|1>`
  with a 7-day retention, named by the git tree the `make harness` job checked
  out. It runs only when `make harness` succeeded **and ran in full** (a harness
  skipped behind an app's check is the next item; one cut by `route_harness` is
  the one after), `action pins` succeeded
  and the `make all` job (each `gate-shard` leg, with shards) succeeded, and
  only after that: a "Re-run failed jobs" after a red `make all` would otherwise
  leave this attempt's `-a1` beside the first attempt's `-a0`, and the push needs
  exactly one record. The suffix is `a1` when `make all` itself ran, `a0` when its
  job passed without running it (an unfilled gate).
- **A pull request an app's check gated records too (`gate.skip_when_checked_by`
  set beside `skip_tested_tree`).** When `gate decision` answers `gated=true`
  with the source `app`, the harness is skipped and the recorder, still never a
  required check, records instead when `action pins` succeeded and `decide`
  succeeded with `gated` exactly `true` and `source` exactly `app`: the artifact is
  `gate-tested-<tree>-a0-app`, the tree and the source read from `decide`'s
  outputs only (`gate-verdict` prints `tree=`, the test merge commit's tree, which
  equals the head's since the verdict requires the head to be up to date), the
  source checked against the closed set `ci|app` (`ci|app|route` with `route_harness`, `skip_tested_tree` and the `make all` job on) before it names anything (on the route path the recorder `if`, which needs `gated == 'false'`, is the guard).
  `make all` is skipped on a gated head, so the record is always `a0`: the push
  still runs `make all`, unless `skip_make_all_job` is on, and skips only the
  harness and `action pins`. A draft never records (`decide` does not run on one),
  and a push whose tree differs from the recorded one (the default branch moved
  before the merge) finds no match and runs everything. **A head only a local
  attestation proved (`skip_when_attested`) is never recorded**: it is a Mac arm64
  run, not CI's amd64 one, so its push runs the harness in CI as before.
  **The trust this changes:** a tree an app's check proved can land on the default
  branch with no CI run of the harness at all, where before the push always ran
  it. The owner accepted it; the net is the nightly run, once
  `SKELETON_SKIP_TESTED_TREE` is `true`, and the shadow reads before that. The push
  side accepts the names `-ci`, `-app` and `-route` (and none, meaning `ci`) at `a0` or
  `a1` (`-route` skips `make all` alone, and only at `a1`), wider than what the recorder writes; only a `gate.yml` edit could write
  the rest, and C2 refuses that push. An `-attest` record, such as one written
  before this rule, is refused.
- **A pull request whose harness `route_harness` cut records `-route` (both
  switches set, the `make all` job on).** The router's scope (`none` or `docs`)
  leaves the harness job running only the router, so `full` stays empty and,
  before this record, the push of that very tree ran `make all` in full although
  the pull request's `make all` had just proved it. The `harness` job now
  exposes the router's `scope` as an output, and the recorder also fires when
  `make harness` succeeded, `scope` is **exactly** `none` or `docs` (anything
  else, empty or junk included, records nothing), `action pins` and the `make all`
  job (each leg) succeeded **and `make all` really ran** (its `ran` output: a
  docs-only run under `skip_paths` or an unfilled gate is skipped, never a red
  job), and, beside a proof switch, `decide` succeeded and
  said `gated` exactly `false` (an app-gated head keeps its own record). The
  artifact is `gate-tested-<tree>-a1-route`: never `a0` (without `make all` the
  record would prove nothing, so the script refuses it, and with `skip_make_all_job`
  the condition is not rendered at all). **It skips `make all` alone**: the push
  reads `skip_make_all=true` and **never** `skip=true`, because the harness proved
  nothing on the pull request; the harness and `action pins` run on the push,
  where the router decides again (a few seconds for `none` or `docs`). An
  `-a0-route` record skips nothing. Like every record, it needs C1 to C5, so one
  live artifact, and `-attest` stays refused.
- **On a push, `gate decision` reads it back.** The job runs `tested-tree` on the
  pushed commit's own checkout and skips the harness and `action pins`, and
  `make all` when the record says `a1`, only when every condition holds: **C1**
  a push of the default branch; **C2** exactly one commit on the previous tip
  (`github.event.before` is its first parent), changing at least one file and
  none of `gate.yml`, `tested-tree` and `.skeleton/project.json`; **C3** exactly
  one pull request for the commit, merged as this very commit, from this
  repository, into the default branch; **C4** the newest `pull_request` run of
  `gate.yml` on that pull request's head, from this repository, completed green
  (a red re-run after an older green one, or a newer run still in progress, is
  the full run); **C5** in one of the green runs (at most 5 are searched), exactly
  one `gate-tested-*` artifact, not expired, named for the pushed tree. Anything
  else, an API error or an invalid value included, is the full run, and the script
  never fails its job.
- **`schedule`** is the nightly (`23 4 * * *`), the catch-up of the skip: a full
  run of the default branch once the skip is live, nothing at all while it is not
  (below). A project without `skip_tested_tree` has no `schedule` trigger.

**Every job that needs `decide` opens its `if` with `always()`**, then the draft
term under `skip_draft_gate`, then `needs.decide.outputs.<skip> != 'true'`. A
`needs` job with an `if` that holds no status function gets an implicit
`success()`, so a decision that failed or was skipped would leave the heavy job
skipped, which a required check reads as passing; `always()` runs the job
instead, and only an output of exactly `true` skips it. It is `always()`, never
`!cancelled()`: a cancelled `decide` must not skip a required job either.
`workflows.test.sh` refuses `!cancelled()` and a missing `always()` on those jobs.
**The price**: a run superseded while `decide` runs still starts its heavy jobs,
which `always()` cannot tell from a live run; and what a heavy job whose steps
are all skipped concludes in a cancelled run (cancelled, or success) is not
verified. The sharded aggregator reads the decision's `skip_make_all` output as
exactly `true` beside the draft flag, and passes a skip of the legs only on one
of the two.

**The repository variable `SKELETON_SKIP_TESTED_TREE`** decides whether any of
it skips, and a pull request cannot change a repository variable:

- exactly `true`: **live**. A push the script proves skips, and the nightly is a
  full run;
- absent or empty: **shadow**. The script decides, writes "would skip" with its
  reason to the job summary and skips nothing; the nightly idles (it skips
  everything, so only `gate decision` bills);
- any other value: **off**. Nothing is computed, and the nightly idles.

The skeleton's own `project.json` turns `skip_tested_tree` on, and that file is
the seed of every template copy, so a new project is in shadow until its owner sets
the variable. Set it by hand, in the repository's Settings, after two or three
days of shadow in which no "would skip" sat on a push whose full run was red.

**One CI run per landed tree, kept on purpose; what each source skips on the
push.** `ci` (the pull request's harness ran in full): the harness, the pins
and, at `a1`, `make all`. `app` (a verdict skipped the pull request's harness,
§ Trusting a gate already run on the head): the harness and the pins, and
never `make all`, which the pull request skipped too (`a0`). `route` (the
router cut the pull request's harness to `none` or `docs`): `make all` alone,
at `a1`; the push runs the harness job again, whose router decides on the
pushed commit and may cut it too, so the harness itself may run as nothing
but the router, and the pins always run. A `ci` or `route` tree has at least
one CI `make all` run on the project's runner, on the pull request or on the
push, and a `ci` tree a harness run in full when a change touches a harness
input. An `app`-gated tree relies on the App's check and the nightly run for
its harness (the accepted trust change above), and a project with
`skip_make_all_job` has no CI `make all` at all.
Stacking the verdict and the push, so that a verdict-gated tree has no CI run
at all, would need the recorder to accept the verdict as a source for
`make all`; this skeleton does not.
**With `skip_make_all_job` the recorder waits for no `make all` result**: that
job is rendered skipped and never runs, so the recorder drops it from its `needs`
and its `if`, and always records `-a0` (the harness and the action pins were
tested, `make all` was not): the push skips the harness and the pins, and the
`make all` job, off anyway, stays off.

**Residuals.**

- **Provenance.** The artifact's run is selected by the head SHA and the
  workflow path, and nothing binds that run to the pull request that merged.
  A user with write access can open a second pull request with the same head
  into a base branch they control and have that run upload a forged
  `gate-tested-<tree>-a1` artifact, so the push of the real merge could skip.
  GitHub lists only open pull requests in a run's `pull_requests`, so after the
  merge the run cannot be bound to the merged pull request that way (a binding
  through that field was tried and refuses every honest push). It is accepted at
  the write-access trust level the local attestation has, and the feature is
  shadow by default. A binding of the run to the pull request that survives the
  merge is future work.
- **Two copies of the mechanism.** The push half runs the pushed commit's own
  `tested-tree`, so C2 refuses a commit that changes the mechanism, judged by
  that same commit; the pull request half (`gate-verdict`, the router) reads the
  base commit's scripts. A hostile pull request's own `gate.yml` is review's job,
  as for every required job.
- **`schedule` lives in the workflow that carries the required checks.** GitHub
  disables the scheduled workflows of a public repository after 60 days without
  repository activity; whether that disables `gate.yml` as a whole is not
  verified, so check it at the first canary.
- **`gate decision` bills about one minute a run it executes**, which is net
  negative on a repository with little traffic; and while the skip is in shadow
  it costs a new project about two billed minutes per merge (`gate decision` on
  the push, `tested tree` on the pull request).
- **The rendered header comment** of `gate.yml` is static template text and
  still says pull requests and pushes only, and two switches: kept so that a
  project that sets none keeps its bytes. This section is the reference.
- **In this repository** every added path counts as a harness input: a suite
  adds an untracked file no manifest entry covers (`sync-paths.test.sh`), and another
  reads any `**/.githooks/pre-commit.local`. That is harmless while this
  skeleton keeps `route_harness`, `skip_when_checked_by` and `skip_when_attested`
  off, and a retired owned doc added back later would route `docs`.
  The classifier skips `skeleton-only` entries here too, so a change to the preview example root's `.terraform.lock.hcl`, which the preview suite's `terraform init` reads, would route `none` under `route_harness`: harmless for the same reason.

#### Trusting a gate already run on the head

**EXPERIMENTAL.** `skip_when_checked_by` and `skip_when_attested` rest on GitHub
API behaviour read from its documentation and not yet observed: the test merge
commit's parents, the compare file cap, check runs that list re-runs with their
app id, statuses newest first with their creator, and the permission endpoint under
the job token. Each acceptance and each refusal stays unvalidated until a
downstream canary has seen it on real GitHub; treat both as unproven before
turning one on. One partial observation, on one downstream project and reported by its own
session: after a local `make all`, `gate-attest post` and `gh pr ready`, the
ready run showed the status `skeleton/local-gate` and `gate decision` green.
Whether the verdict became `gated=true` (the heavy jobs skipped) was not
reported, so GitHub's acceptance of the attestation by the verdict stays
unobserved, as do its refusals and every check-run case.

A pull request whose head already carries a proof that `make all` passed on it
may skip its own `make harness` and `make all`. Two sources, each its own key,
either or both, read by `.github/scripts/gate-verdict` in the `gate decision` job
(a script a project's own workflow may run too; its header is the contract, and
`.github/scripts/gate-verdict.test.sh` its suite):

- **(a) `skip_when_checked_by`**: a GitHub App's check run, `{"app_id": <int>,
  "check": "<name>"}`. The check run of that name from that app is green on the head.
  Maestro posts no such check today (`docs/maestro.md` § Skipping CI on what
  Maestro's gate already passed), so for a Maestro pull request only (b) can hold.
- **(b) `skip_when_attested`**: the commit status `skeleton/local-gate`, which
  `.github/scripts/gate-attest post` writes after a developer's `make all` passed
  on exactly that tree. It needs `skip_draft_gate`: the status is posted after
  the push, so only the run that marking the pull request ready starts can read
  it, and a draft run would already have run everything.

**The verdict is `gated=true` only when all of it holds**, and any doubt is the
full run: a pull request into the default branch from this repository (a fork is
refused); the test merge commit has exactly two parents, the second the head and
the first `github.event.pull_request.base.sha`, which the job passes as
`VERDICT_BASE_SHA` and checks out its scripts at (never the moving default
branch, which a merge in between would change; condition 4b below also requires the event's base to be the branch's live tip); the compare of that base with the
head is `ahead`, not behind, and lists 1 to 299 files (GitHub lists at most 300
with no truncation flag, so 300 is read as truncated); every name is printable
ASCII and `harness-inputs` finds none of them a harness input (§ Routing the
harness: the list is the same, plus `harness_inputs`); and a source holds.

**The base must be the base branch's live tip** (condition 4b). The event's base
is the base as of the pull request's last sync: a `ready_for_review` event does
not refresh it, and the test merge commit can be as stale, so the two-parent and
compare checks alone pass a head that never met code merged since. The verdict
reads `GET git/ref/heads/<base>` (a plain branch name only, else refused) and
requires its commit to equal `VERDICT_BASE_SHA`; a moved tip, an API error or a
malformed answer is `gated=false`, for both sources. The cost: a pull request
whose base moved between its last sync and ready runs the full gate, which is
the right outcome.

**A source answers green, absent or red.** Absent means no matching record at
all: no check run of that name from that app, no status of that context. Red is a
matching record that is not green: a failure, in progress, neutral, on another
sha, an unreadable answer or an API error, or an attestation whose creator is a
bot or lacks permission (below). **Both sources are read, and one red vetoes the
other's green**: with both set, one red makes the whole verdict `gated=false`
even if the other is green, only an absent source falls through to the other, and
two absent sources are refused. With one source configured the verdict is that
source's alone. The jobs skip on an exact `gated=true` only (`skip_harness` and
`skip_make_all`); `action pins` is skipped by `skip_tested_tree` alone, never by a
verdict.

**An attestation's creator must be able to write.** Its creator is a user login
(a bot is refused) and `GET collaborators/<login>/permission` answers with
`.permission` `admin` or `write` (GitHub maps `maintain` to `write` and `triage`
to `read`). The role name never decides, since a custom role can carry any name;
it is printed for diagnostics only, and a 403 or 404 there is red.

**What a local attestation is not.** `gate-attest` records, under the common git
dir, the tree a whole `make all` passed on, and `post` publishes it for a commit
whose tree is the same. It does not see: ignored files and the targets of
symlinks that point outside the repository; case-only renames on a
case-insensitive filesystem; `core.fileMode=false`; clean filters; and
environment variables (`COVERAGE_MIN=0 make all`, a `?=` knob, tool environment
such as `PYTEST_ADDOPTS`). Only a command-line variable, `-i` and a
command-line or `-e` `PARALLEL` are detected, by `ATTEST_WHOLE_GATE` in
`skeleton.mk`, and `begin` and `record` then record nothing. A worktree whose
index view could lie (assume-unchanged or skip-worktree entries, sparse
checkout, `core.ignoreStat`, a gitlink) is refused. A Mac arm64 attestation is
not a CI amd64 run: the push always runs CI on a tree only an attestation proved,
unless `skip_tested_tree` proves a CI run of this tree (§ Skipping a tree already
tested on main). A local attestation is trusted at write-access level: anyone
who can push can post the status, so the trust is the permission check above and
no more. A verdict from an app is as strong as that app's gate configuration
(`docs/maestro.md` § Skipping CI on what Maestro's gate already passed).

#### Running the gate locally before ready

`.github/scripts/local-gate` is the developer's side of `skip_when_attested`: its
header is the contract and `.github/scripts/local-gate.test.sh` its suite. `land`
runs it once, just before a pull request is marked ready
(`.claude/skills/land/SKILL.md` § Ready for review); it never posts a status,
`gate-attest post` does.

- **`local-gate check` is advice.** It prints one line and exits 0 (`run:`), 1
  (`skip:`) or 2 (`cannot tell:`). It says skip inside GitHub Actions, when this
  checkout's `.skeleton/project.json` does not set `gate.skip_when_attested` to
  `true`, when `PARALLEL` names neither `harness` nor `harness-linux` (except as the next bullet says; an
  attestation would then stand for a gate that ran no guard suite, and a green
  verdict skips CI's `make harness` job), when the worktree is not exactly
  `HEAD`'s tree (untracked files count, as they do for `gate-attest tree`), and
  when `gate-attest` already holds a record for that tree. It says run, whatever
  the switch, when `gate.skip_make_all_job` is `true` (except as the next bullet says): that project runs
  `make all` outside GitHub Actions, so CI has no `make all` job to replace. It
  cannot tell outside a worktree, before the first commit, with a `project.json`
  it cannot read, where `make gate-ready` refuses (a gate target still a
  placeholder), or where `gate-attest tree` refuses. It does not predict the
  verdict: a head behind its base, a harness input among the changes, more files
  than the compare lists, or a base that moves before ready makes CI run
  everything anyway, and the local run is then spent.
- **Attested, no `make all` job and no guard suite: cannot tell.** With
  `skip_when_attested` and `skip_make_all_job` both `true` and `PARALLEL` naming
  neither `harness` nor `harness-linux`, CI has no `make all` job and the gate
  runs no guard suite, so an attestation would stand for nothing and `make all`
  would run nowhere. `check` exits 2 and `run` stops there; add `harness-linux`
  to `PARALLEL`, or run `make all` by hand and post nothing.
- **With `release_tags.skip_pull_requests` true, the mode changes the answers.**
  GitHub tests no pull request then, so `check` says run on every one, whatever
  `gate.skip_when_attested` says, and `check`'s one line and `run`'s last line carry
  `release_tags.skip_pull_requests <code>:` after their word, which `land` acts on:
  it runs the gate, posts the status `skeleton/local-gate` through `gate-attest
  post`, or reports the on-demand run. The mode is on only when `render_tags.py
  --declaration` accepts the block; a raw `true` it refuses is `config`. `PARALLEL`
  must name `harness-linux` (whose `check` must pass) or, on Linux only,
  `harness`. The script's header owns the codes and what each means.
- **With the switch off, it says skip** unless `gate.skip_make_all_job` is
  `true` (it then says run, above). That is the default and this
  skeleton's own setting: CI reads no attestation, so a local run would save
  nothing, and the first full feedback on a pull request is CI's run when it is
  marked ready. That is intended. A project turns `skip_when_attested` on, with
  the `skip_draft_gate` it needs, to gain from a local run.
- **`local-gate run`** takes one of its clone's slots, then its worktree's lock,
  and never waits for either. A clone has N slots, 3 by default; a machine sets
  N once with `git config --global skeleton.localGateSlots <n>`, a whole number
  from 1 to 16, read from the global scope only (a value in a clone's, a
  worktree's or the system config is ignored). Any other value, the empty one
  included, says `cannot tell` and exits 2 before any lock and before
  `make all`; so does a global config git cannot read (a file it may not open,
  or no home directory), where it never falls back to the default of 3. Slot 1 is a `flock` on
  `<git common dir>/skeleton-local-gate.lock` and slot k on
  `skeleton-local-gate.<k>.lock`, held on a file descriptor the script keeps
  open and `make all` inherits; the first free slot wins, and with none free it
  says skip. The worktree lock is a `flock` on
  `<git dir>/skeleton-local-gate.worktree.lock`, also inherited, so two runs
  never gate one worktree. Every linked worktree of a clone shares its slots;
  two separate clones have their own, so the total across clones and projects on
  one machine is not bounded. The kernel drops each lock when the last process
  holding its descriptor exits, so a killed run frees both with no reclaim step;
  nothing is written to the lock files or deleted. A process `make all` started
  that outlives it keeps both locks until it exits. Two worktrees at one tree can
  both run: that wastes a run but is safe, records are keyed by tree.
  **The condition, now every machine's by default**: a project's gate targets
  must not contend across worktrees for a real resource (a fixed port, a shared
  database or schema, a Docker container, volume or network name, or a fixed
  path outside the worktree). The skeleton's own targets meet it, and nothing
  checks it: a machine where it fails sets `skeleton.localGateSlots` to 1. The
  decision is docs/decisions/2026-11-19-local-gate-slots.md.
  Under its locks it checks again, then runs plain `make all`, no variable and no
  flag, which records the tree through `ATTEST_WHOLE_GATE` and `gate-attest`, and
  reports whether that record exists: 0 recorded (post it), 1 skip, 2 cannot
  tell, 3 `make all` failed, 4 it passed and recorded nothing (the tree or `HEAD`
  moved during the run, or a variable or `-i` reached `make` through
  `MAKEFLAGS`).
- **What it guarantees**: never again on a tree it already recorded, never two
  on one worktree, and at most N at once in one clone. A failed run is run again once fixed, exit 4 leaves
  the tree runnable, a changed tree is a new tree, and a default branch that
  moves after the run is left to CI, whose verdict refuses a stale base
  (condition 4b above; in the tags-only mode no pull request run exists, and the
  tag's run is the net), and is never chased with a second run. It does not check
  the local toolchain against CI's pins.

#### Jobs a project does not run in CI

**`skip_make_all_job`** is for a project that runs `make all` outside GitHub
Actions. The job (`gate`, or every `gate-shard` leg) stays in `gate.yml` under
`if: ${{ false }}` and a comment: a job that is not rendered leaves a required
`make all` pending forever, a job skipped at job level reports `skipped`, which
a required check reads as passing and which bills nothing. It is refused beside
`shards`, a non-empty `gate.skip_paths` and a non-empty `gate.cache`, each of
which shapes a job this switch never runs, and `make doctor` no longer says a
toolchain is missing for a job that never runs. Never turn it on in a seed: this
skeleton's own `project.json` is copied into every project, and on, a new project's
`make all` would stay off even after it fills its placeholders.

**`skip_flake_check_job`** omits the `flake check` job whole, with no `if: false`
left behind: it is never a required check, and a kept skipped job would be noise.

#### Routing the harness

**`route_harness`** lets a change that touches no harness input run less of
`make harness`. A step at the top of the harness job, `fetch-depth: 2`, reads
`.github/scripts/harness-route` and `harness-inputs`, the manifest and
`project.json` from `HEAD^1` (the base tip, or the pushed commit's parent), never
from the change itself, and prints a scope. Only a pull request into the default
branch, or a branch push of exactly one commit (`github.event.before` is `HEAD^1`), is
routed; a tag's push (`release_tags`), any other event, any doubt, any entry that is not a plain add or modify, a
symlink, a gitlink, or a classifier that fails to run is `full`.

- `full`: the whole harness, the install step included.
- `docs`: an `.md` file changed and no input did, and the harness job runs
  `make harness-docs` (the doc-link check and `docs-check`) after the install.
- `none`: no input and no doc, and the job installs and runs nothing; it still
  reports success, so the required `make harness` is green.

**The input list is `harness-inputs`'s, one derivation for the router and the
verdict** (`python3 -I .github/scripts/harness-inputs list` prints it): every
manifest entry but a `skeleton-only` one (never shipped, so in a project only the project's own file sits there); the `.github`, `.claude`, `.githooks`, `.codex`,
`.agents` and `.skeleton` trees; `AGENTS.md`, `CLAUDE.md`, `GEMINI.md`,
`.maestro.yml` and `.gitmodules` at the root; any `*.py` at the root and any
`<dir>/__init__.py` one level down (a planted `json.py` or `json/` shadows a module for
the harness's non-isolated Python); a `Makefile`,
`GNUmakefile`, `makefile` or `.gitattributes` at any depth (an eol rule rewrites
every harness file); and any `*.mk`, `*.tf` or `*.tf.json`, since
`allowlist-reach --check` reads every `*.tf`, nested repositories included. A path
outside printable ASCII or not normalised is an input. Matching is ASCII
case-folded. `gate.harness_inputs` adds to it: at most 32 globs in the
`skip_paths` grammar (a literal first segment, anchored, no repeat), protected
roots accepted since each is an input already, and refused when none of
`route_harness`, `skip_when_checked_by` and `skip_when_attested` is set, as
nothing would read it. An extra, from `project.json` or the verdict's
`VERDICT_EXTRA_INPUTS`, is validated like `skip_paths`, and an invalid one, or an
empty list of paths on stdin, makes the classifier exit 2, which every caller
reads as an input.

**Residuals.** The input list misses a file the `Makefile` includes under a name
other than `*.mk`, and a project suite that reads application files the project
has not declared in `gate.harness_inputs`: declare them, or leave `route_harness`
off. A project whose `Makefile` does not include `skeleton.mk` has no `harness-docs`
target and must add one itself before turning `route_harness` on, or a `docs` scope
fails. Environment drift (a floating runner image, an unpinned PyYAML) surfaces
only at the next full harness, and with no `skip_tested_tree` nightly there is none
of its own.

### Restoring a toolchain cache in the gate

A gate that downloads its modules and rebuilds its compiler cache on every run
pays for both each time. `gate.cache` lets the `make all` job (each
`gate-shard` leg) restore a cache on every run, pull requests included, while
only a run of `main` ever writes one, a push to `main` and, with
`gate.skip_tested_tree`, the nightly run of the default branch:

```json
"gate": {"cache": [
  {"name": "go", "paths": ["~/go/pkg/mod", "~/.cache/go-build"], "key": "go-{os}-{shard}.{hash:**/go.sum}"},
  {"name": "npm", "paths": ["~/.npm"], "key": "npm-{os}-{hash:web/package-lock.json}"}]}
```

With `shards`, each leg of that example renders, right after its readiness
step:

```yaml
      - name: "Restore the go cache"
        id: restore-go
        if: "steps.targets.outputs.filled == 'true'"
        uses: actions/cache/restore@5a3ec84eff668545956fd18022155c47e93e2684 # v4.2.3
        with:
          key: "go-${{ runner.os }}-${{ matrix.shard }}.${{ hashFiles('**/go.sum') }}-${{ github.run_id }}"
          path: |
            ~/go/pkg/mod
            ~/.cache/go-build
          restore-keys: "go-${{ runner.os }}-${{ matrix.shard }}.${{ hashFiles('**/go.sum') }}-"
```

and, after `make gate-shard`, as its last steps:

```yaml
      - name: "Save the go cache"
        if: "steps.targets.outputs.filled == 'true' && github.event_name == 'push'"
        uses: actions/cache/save@5a3ec84eff668545956fd18022155c47e93e2684 # v4.2.3
        with:
          key: "${{ steps.restore-go.outputs.cache-primary-key }}"
          path: |
            ~/go/pkg/mod
            ~/.cache/go-build
```

The npm entry renders the same pair. `.skeleton/render_cache.py` owns every
shape and pins the action; `.github/scripts/workflows.test.sh` compares each
step whole with what the project's `gate.cache` renders to, and refuses any
other cache step anywhere in `gate.yml`.

**The key is a prefix plus the run.** GitHub never overwrites a cache entry,
so every save is a new one, `<prefix>-<run id>`. A restore asks for that exact
key, which no earlier run saved, then falls back to `restore-keys`, the prefix
and `-`, which GitHub answers with the newest entry whose key starts with it.
Each run therefore restores what the latest green run of `main` saved under
the same prefix; there is no date token, the run id is what refreshes the
cache. Put the lockfile's hash in the prefix (`{hash:…}`) and a dependency
change misses and runs cold until `main` saves the new one; leave it out and
the newest cache restores whatever changed, and the tool fetches the
difference. A miss never fails the job: there is no `fail-on-cache-miss`.

With `gate.skip_tested_tree` the save's condition ends in
`github.event_name != 'pull_request'` instead: a push to `main` and the nightly
`schedule` run of the default branch save, the latter only when its `make all`
job runs (a skipped job saves nothing, and in shadow the nightly skips it). Both
execute `main`'s code, so the trust boundary is unchanged.

With `release_tags` (`docs/release-tags.md`) the save's condition ends in `github.event_name == 'push' && github.ref_type == 'branch'`: a tag's run restores like any other and never saves, since an entry saved there would sit in that tag's own scope, which no pull request and no other tag restores from. Under `release_tags.skip_default_branch_push` `gate.yml` takes no push of a branch, so it saves nothing: a restore finds only what another workflow of the project saved on the default branch under the same prefix and paths, and otherwise runs cold (`docs/release-tags.md` § The cache on a tag, and warming it).

**The key is computed once, by the restore.** The save takes it from the
restore's `cache-primary-key` output, through the restore's `id`
(`restore-<name>`), and never evaluates `hashFiles` again: `make all` can
create or rewrite a hashed file (an installed `node_modules/**/package.json`,
a `Cargo.lock` that `cargo test` creates, a `go.sum` it rewrites), and a save
that hashed afterwards would write under a prefix no restore asks for, every
run a cold miss while the job stays green. The save's condition holds the
restore's, so a save runs only where its restore ran and set that output.

**The key's length is bounded where `actions/cache` bounds it**: 512
characters, on the key at run time. The renderer refuses a key whose worst
case passes `MAX_EXPANDED_KEY_LENGTH`, counting each `{shard}` at the longest
shard name (`MAX_SHARD_NAME_LENGTH`), each `{hash:…}` at 64, `{os}` at 7 and
the run id at 21, besides the `MAX_CACHE_KEY_LENGTH` cap on what the project
writes.

**The key grammar is closed**, and the project never writes `${{`:

- literal characters `[A-Za-z0-9._-]`, the key opening with a letter or digit,
  so its prefix is always the project's own;
- `{os}` renders `${{ runner.os }}`;
- `{shard}` renders `${{ matrix.shard }}`, one cache per leg, and is refused
  without `shards`. A key without it is shared by every leg: each leg saves
  the same key, the first to finish wins and the others log that it exists.
  A restore matches by prefix, so with shards named `api` and `api-e2e` a key
  that ends at `{shard}`, or goes on with a literal a shard name can start
  with (`-v1` against a shard `api-v1`), lets the `api` leg restore
  `api-e2e`'s entry; a `{hash:…}` right after `{shard}-` is safe, a hash holds
  no `-`. Follow `{shard}` with `.` or `_`, which no shard name holds
  (`go-{os}-{shard}.{hash:**/go.sum}`), or name no shard as a prefix of
  another;
- `{hash:<glob>}` renders `${{ hashFiles('<glob>') }}`, a hash of files in
  the checkout: the glob is relative and `/`-separated, `**` a whole segment
  and `*` within one, letters, digits, `.`, `_` and `-` otherwise (no quote,
  backslash, brace or `!`), no `.`, `..` or empty segment, at most
  `MAX_HASH_GLOB_LENGTH` characters, and at most `MAX_KEY_HASHES` per key.

Nothing else: no other token (`{date}`, `{github.head_ref}`), no `$`, no
space. Names and keys are unique among the entries.

**The paths are a closed list** (`CACHE_DIRS`), package managers' and
compilers' own directories under the runner's home: `~/.cache/go-build`,
`~/go/pkg/mod`, `~/.cache/golangci-lint`, `~/.npm`, `~/.cache/yarn`, `~/.local/share/pnpm/store`,
`~/.cache/pip`, `~/.cache/uv`, `~/.cargo/registry`, `~/.cargo/git`,
`~/.m2/repository`, `~/.gradle/caches` and `~/.gradle/wrapper`. Anything else
is refused: a workspace path (`node_modules`, `.`, `$GITHUB_WORKSPACE/…`), an
absolute path, a `..`, a glob, a trailing slash, and a directory of
executables on `PATH` (`~/.cargo/bin`, `~/go/bin`). A path is listed once
across every entry.

**Where the steps sit, and when they run.**

- The restores come right after the readiness step (and the `skip_paths`
  decision), **before the toolchain**, so its install steps (`go mod
  download`, `npm ci`, `uv sync`) find the restored downloads. No setup action
  the renderer accepts writes to these directories first: their own caches are
  off (§ The bounds).
- They run under the job's condition, the readiness and, with `skip_paths`,
  the decision's: an unfilled or skipped gate restores nothing.
- The saves are the job's last steps, after `make all` (`make gate-shard`),
  under that condition and `github.event_name == 'push'`, or, with
  `gate.skip_tested_tree`, `github.event_name != 'pull_request'`, and with `release_tags` also `github.ref_type == 'branch'`. An `if` naming
  no status function is `success() &&` it, so a job whose own run failed or was
  cancelled saves nothing; `gate.yml` takes a push on `main` and, with
  `skip_tested_tree`, the nightly run of the default branch, and the
  `skip_paths` decision never skips either.
- **With `shards`, a leg saves after this leg's run passed, not the whole
  gate's.** The matrix runs `fail-fast: false`, and each leg's `success()` is
  its own: a leg that passed saves although another leg, and with it the
  aggregating `make all` check, is red. What it saves is still what the
  commit pushed to `main` produced.
- The `flake check` job gets no cache step, nor do `make harness` and `action
  pins`. `setup-go`, `setup-node` and `setup-uv` keep their own cache off: the
  profile rules are unchanged, and the renderer's steps are the only cache
  steps `gate.yml` may hold.
- Permissions stay `contents: read`. The cache action reaches GitHub's cache
  service with the runner's own runtime credential, not `GITHUB_TOKEN`'s
  scopes; `actions: write` is what the REST API asks to list or delete caches,
  which nothing here does.

**The threat model.**

- **Only a run of `main` saves (a push to `main`, the nightly run with
  `skip_tested_tree`), and that is the boundary.** The path list is
  not: `~/.gradle/wrapper` holds the Gradle distribution a build runs and
  `~/.cache/go-build` compiled objects linked into the test binaries, so a
  cache is exactly as trusted as the run that wrote it. A pull request's run
  reaches no save step: the event condition is in the rendered `if`, and the
  guard pins it.
- **A pull request that edits `gate.yml` writes only its own merge ref.** Its
  run executes its own copy, so it can save; GitHub scopes that save to
  `refs/pull/<n>/merge`, which only that pull request's own later runs
  restore, never `main` nor a sibling branch.
- **What a run restores from.** A push or nightly run restores from its own
  branch, here `main`; a tag's run (`release_tags`) from its tag's scope, which nothing here writes, and from the default branch. A `pull_request` run restores from its own merge ref, from its base
  branch and from the default branch; `gate.yml` takes pull requests into any base, but saves on
  a run of `main` alone, so a base branch other than `main` holds nothing
  this workflow wrote: its scope is empty here, unless another workflow saves
  there under the same prefix.
- **A poisoned `main` cache needs code already on `main`.** Only a run of
  `main` (a push, or the nightly run), after that job's (or leg's) run passed, saves, and what it saves is
  what merged, reviewed code produced.
- **Nothing is restored into the workspace**: every path is a home cache
  directory, so a restore cannot plant a file the checkout holds (a
  `Makefile`, a script), and none sits on `PATH`; what the directories
  themselves hold is trusted because of who saves them, above.
- **A pull request cannot force a key collision**: the prefix is project data,
  rendered from `project.json`, and a `{hash:…}` of the pull request's own
  lockfile only selects among `main`'s saved entries, all trusted.

**The residual**: a cache restored on a pull request's run came from `main`'s
trusted run, and that pull request's tests can read it, as they can read
anything on the runner. No secret lives there; a project whose toolchain writes
a credential into one of these directories must not list it.

**What it costs**: every saving run, the nightly included, uploads each entry anew, and the
repository's cache store is bounded (10 GB by default, entries unused for 7
days evicted, least recently used first), so a large build cache saved per leg
and per push can evict its own entries; key per shard only where the legs
build different things. GitHub's job-level `cache-mode` key, which narrows a
job's cache access further, is not rendered.

**Measuring the saving.** A restore step's log reads `Cache restored from key:
<key>` on a hit and `Cache not found for input keys: …` on a miss; a save
step's log names the key it saved. Compare the job's duration, and the install
steps' own (`go mod download`, `npm ci`), on runs before and after the first
run of `main` that saves; a cache whose hit saves nothing is one to remove.

#### Ready-to-copy entries per toolchain

Six toolchains have an entry to paste into `gate.cache`, each the object the
section's example shows. `.github/scripts/gate-cache-models.test.sh` reads
these blocks from this file and runs each through the renderer's own
validation, so an entry the renderer would refuse is red in `make harness`.

```json gate-cache-model
{"name": "go", "paths": ["~/go/pkg/mod", "~/.cache/go-build"], "key": "go-{os}-{hash:**/go.sum}"}
```

```json gate-cache-model
{"name": "golangci-lint", "paths": ["~/.cache/golangci-lint"], "key": "golangci-lint-{os}-{hash:**/go.sum}"}
```

```json gate-cache-model
{"name": "npm", "paths": ["~/.npm"], "key": "npm-{os}-{hash:**/package-lock.json}"}
```

```json gate-cache-model
{"name": "pnpm", "paths": ["~/.local/share/pnpm/store"], "key": "pnpm-{os}-{hash:**/pnpm-lock.yaml}"}
```

```json gate-cache-model
{"name": "uv", "paths": ["~/.cache/uv"], "key": "uv-{os}-{hash:**/uv.lock}"}
```

```json gate-cache-model
{"name": "cargo", "paths": ["~/.cargo/registry", "~/.cargo/git"], "key": "cargo-{os}-{hash:**/Cargo.lock}"}
```

The command in the table prints the directory the tool uses on the runner
(`~` read as `$HOME`). It must be the entry's path or a directory inside it (a
versioned subdirectory counts); for cargo it is the parent of both paths, and
the entry fits when that is the printed directory.

| Entry | Command | Prints, when the entry fits |
|---|---|---|
| go | `go env GOMODCACHE GOCACHE` | `$HOME/go/pkg/mod` and `$HOME/.cache/go-build` |
| golangci-lint | `golangci-lint cache status` | `Dir: $HOME/.cache/golangci-lint` |
| npm | `npm config get cache` | `$HOME/.npm` |
| pnpm | `pnpm store path` | a path inside `$HOME/.local/share/pnpm/store`, such as its versioned `v10`; it moves with `PNPM_HOME`, `XDG_DATA_HOME` or an explicit `store-dir` |
| uv | `uv cache dir` | `$HOME/.cache/uv` |
| cargo | `echo "${CARGO_HOME:-$HOME/.cargo}"` | `$HOME/.cargo`, the parent of both paths |

- Copy the entries the toolchain uses, at most `MAX_CACHE_ENTRIES`, any of them
  together: no two share a name, a key or a path.
- Another directory `CACHE_DIRS` admits (yarn, pip, Maven, Gradle) is written
  by hand from the section's first example.
- The suite proves an entry is admissible, not that the tool uses its
  directory. When the command prints another directory, the entry restores and
  saves a directory the tool never reads: at best nothing is cached, and once
  it holds old contents every save uploads them again. The remedy: configure
  the tool to use the entry's directory, or leave the entry out.
- Every key hashes its lockfile. A dependency change restores nothing until the
  next save by a run of `main`, and an entry never carries what an older
  lockfile needed.
- With shards, an entry as written is shared by every leg. Legs that build
  different things insert `{shard}.` after `{os}-`
  (`go-{os}-{shard}.{hash:**/go.sum}`).
- `cargo` caches downloads, never `target/`: a workspace path, which the gate
  never restores.
- A job outside `gate.yml`, which may take pushes on any branch, gets the same
  split by hand:
  - `actions/cache/restore` on every run, pinned at `CACHE_ACTION_SHA` of
    `.skeleton/render_cache.py`;
  - `actions/cache/save` only under
    `github.event_name == 'push' && github.ref == 'refs/heads/main'`, as the
    job's last step, its `if` naming no status function (never `always()`), so
    a failed run of `main` saves nothing;
  - the save uses the key the restore computed, read from its
    `cache-primary-key` output through the restore's `id`, never a second
    `hashFiles` (the paragraph **The key is computed once, by the restore**,
    above);
  - a pull request's own save reaches only its merge ref (the paragraph **The
    threat model**, above).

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
A lookup GitHub refuses fails there too; a rate limit fails everywhere, since
anyone who can trigger runs can cause one. Locally, any other refusal (an org's
IP allow list, a 5xx, no network) warns once per action, unless not one pin
could be compared, which fails.

**An org a project accepts as unverifiable** is listed in `.skeleton/project.json`
`action_pins.accepted_unverifiable`, with who accepted it, when, and why — for an
org whose IP allow list refuses GitHub-hosted runners, so CI can never compare its
pins. Under `--require-resolution`, a plain 403 on a listed org's lookup then warns,
naming the acceptance, instead of failing. Nothing else changes: that org's 401, 5xx,
network failure, missing tag, invalid answer and rate limit still fail, `--fix`
still fails, and every other org stays strict. It is an accepted risk, and it is
org-wide and open-ended: every present and future repository and tag of that org,
no expiry — an impostor SHA from its fork network is not compared in CI.
`accepted_by` is an assertion; the reviewed commit that adds the entry is the
evidence. A local run is unchanged, so a file whose only actions are an accepted
org's still fails there when not one pin could be compared. The list is read
through `render_pins.py`, so a `project.json` that does not parse fails the check
too, locally as in CI.

`bash .github/scripts/verify-action-pins.sh --fix` pins a mutable tag ref in
place: a plain `uses: owner/repo@<tag>` line becomes `…@<sha> # <tag>`. Tags
only — a branch is refused — and a flow-style or quoted line, or one whose
comment mentions `uses`, is left for you to pin by hand. It exits non-zero while
anything stays unpinned or unchecked.

### Raising the `AGENTS.md` ceilings

`docs-check` holds `AGENTS.md` to three byte budgets (`docs/instructions.md`
§ Who reads `AGENTS.md`, and why it stays lean). A project whose own § Project
cannot fit `OUTSIDE_MAX`, or whose whole file cannot fit `ROOT_MAX`, raises
those two in `.skeleton/project.json`:

```json
"docs_check": {"root_max": 131072, "outside_max": 98304,
               "reason": "<why it cannot shrink yet>", "accepted_by": "<who>", "accepted_on": "YYYY-MM-DD"}
```

- **It is the human's to accept**, like an unverifiable action org: `accepted_by`
  is an assertion, and the reviewed commit that adds the block is the evidence.
  An agent never adds or raises one to make the gate pass.
- **It only raises.** `BLOCK_MAX`, the skeleton's own block, is never derogated,
  and a value under the default is refused, so a derogation cannot lower a
  ceiling either.
- **Codex truncates past `project_doc_max_bytes`** (32768 unless
  `.codex/config.toml` raises it), dropping the tail of the file silently.
  `docs-check` fails a `root_max` above it, so raise `project_doc_max_bytes` to
  at least `root_max` in the same commit. Every agent still pays for the bytes
  in every session.
- **It is never silent.** Every `docs-check` message that uses a raised ceiling
  names the derogation, its values, reason, who and when, and so does its passing
  line; `make doctor` prints it as a `·` line.
- **It can carry a deadline.** `expires_on` (at most 180 days after `accepted_on`) and `remediation_owner` are optional; once `expires_on` is past the block is refused and the default ceilings hold, and `DOCS_CHECK_TODAY=YYYY-MM-DD` stands in for the date only together with `DOCS_CHECK_TESTING=1` (tests); an override prints `docs-check: clock overridden to <date> (DOCS_CHECK_TODAY)`, and the variable alone is ignored with a one-line notice.
- **A block that does not validate fails `docs-check`**, and the defaults hold
  under it: a bad derogation neither passes nor lowers anything. So does a
  `project.json` that does not parse.
- **The sync's budget lines** (§ What a sync says) measure against the same
  ceilings, read through the `render_docs.py` the sync ships: a derogated
  project within its raised ceilings draws none, and one that does not read
  (a dangling symlink included) is named, the defaults holding. A raised
  `root_max` past Codex's `project_doc_max_bytes` draws the line `docs-check`
  fails with, in the same words. What each then measures the file against
  differs: `docs-check` keeps the raised `root_max`, the sync lowers its own
  ceiling to Codex's figure, never under the default, and its root line names
  both figures when Codex reads less than the default.
- **`project_doc_max_bytes` has one reader**, `render_docs.py --codex-cap`,
  which `docs-check` and the sync both call: a TOML decimal integer, `_`
  between digits allowed (`65_536`), no leading zero, at most
  9223372036854775807. A value written any other way (hex, a sign, a float, a
  string, a leading zero, a larger number) fails `docs-check`, naming its line.
  The reader is line-based, not a TOML parser, and has one known gap, which
  errs high: a `project_doc_max_bytes = …` line inside a multi-line `"""`
  string, in a file with no real top-level key, is read as the value, while
  Codex (a valid TOML reader) sees a string and keeps its default 32768: the
  check then believes Codex reads more than it does and can pass a file Codex
  truncates. The file is unlikely, but the gap is real: keep the key at the top
  level of the file.

### Sizing a delivery unit

The optional `delivery` block of `project.json` sets the size a delivery unit (an
issue, or an epic lot) is expected to stay within. It is validated and never
rendered, and it only produces **warnings**, in `/specify`, `spec-audit` and
`spec-check`: no refusal comes from its numbers (the `Expected size` line itself is
refused when missing at the session audit, or malformed). Every key is optional, and an absent key or an absent block
takes the default.

| Key | Default | Rule |
| --- | ------- | ---- |
| `min_implement_minutes` | 45 | integer, `0 <= min < max` |
| `max_implement_minutes` | 90 | integer, `max <= 120` |
| `max_production_lines` | 1000 | integer, 50 to 2000 |
| `max_risk_production_lines` | 400 | integer, 50 to 2000, at most `max_production_lines`; the ceiling of a unit owning a path under `.github/`, `terraform/`, `.githooks/`, `.claude/hooks/` or a configured migration directory |

A boolean, a string or a float is refused, and so is any other key; each refusal
names the key (`delivery.max_risk_production_lines: 700 is over ...`). The numbers
are a project's own measurements: the skeleton's defaults are unverified here, and a
project that measures otherwise sets its own.

```json
"delivery": {"max_production_lines": 700}
```

**`render_delivery.py` is the one validator and the one reader**, and holds the
defaults; no other code spells them. Read the limits of a project with:

```bash
python3 -I .skeleton/render_delivery.py --limits <project.json>
# MIN=45 MAX=90 LINES=1000 RISK_LINES=400
```

It prints the defaults when the file or the block is absent. A file that does not
parse, a block that does not validate, and a block in a file whose `version` is not
3 exit 2 with the problem on stderr and nothing on stdout. To read a project at a
given ref, write `git show <ref>:.skeleton/project.json` to a file and pass it.

### What `make skeleton-render` writes

It rewrites `.github/workflows/gate.yml` and `.github/workflows/gate-on-demand.yml`
in full, each from its template in `.skeleton/templates/` and this file. A hand
edit of either is lost the next time it runs, and fails `make harness` until then. The change goes in `project.json`,
followed by `make skeleton-render`, and `project.json` and the rendered workflows are committed together.
A project whose `Makefile` does not include `skeleton.mk` has no
`skeleton-render` target of its own: run `make -f skeleton.mk skeleton-render`.

## A database for the gate

Tests that need a database have no `services:` block to lean on: the schema
(`.skeleton/render`'s header) holds `toolchain.profiles` and refuses every
other key, and a step is a `run` or a
pinned `uses` and nothing else, so a job-level `services:` cannot be rendered.
The supported way is a `run` step in the `gate` profile that starts the
database in a container. `gate.yml`'s gate job renders `base` then `gate`
(`ROLE_PROFILES["gate"]` in the renderer), so the database is there when
`make all` runs.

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
  so it runs only once the gate is filled (`make gate-ready`).
- **Put it in `gate`, not in both profiles**: both render into the gate job, and
  a second `docker run` fails on the container name and the port.

### Temporal for a shard's tests

Workflow tests that talk to a Temporal server follow the same recipe, with the
dev server in a shard's own profile (§ A toolchain per shard) so only the leg
that needs it starts it, and `gate` stays free of the container name and port
(the leg installs `base`, its profile, then `gate`, so the server is up before
`make all` runs that leg's targets):

```json
{"toolchain": {"profiles": {"base": [], "gate": [],
  "workflows": [{"name": "Start Temporal", "run": [
    "docker run -d --name gate-temporal -p 127.0.0.1:7233:7233 temporalio/temporal:<version>@sha256:<digest> server start-dev --ip 0.0.0.0",
    "for attempt in $(seq 1 30); do",
    "  if (exec 3<>/dev/tcp/127.0.0.1/7233) 2>/dev/null; then",
    "    echo \"TEMPORAL_ADDRESS=127.0.0.1:7233\" >> \"$GITHUB_ENV\"",
    "    exit 0",
    "  fi",
    "  sleep 2",
    "done",
    "docker logs gate-temporal",
    "echo \"Temporal did not accept connections within 60 seconds\" >&2",
    "exit 1"
  ]}]}},
 "shards": [{"name": "workflows", "targets": ["workflow-test"], "profile": "workflows"}]}
```

- **Everything above holds here**: the digest pin, the bounded loop that ends in
  a non-zero exit, the throwaway server on loopback only, and the variable named
  for the project's config module.
- **`--ip 0.0.0.0` is inside the container**: the dev server binds the
  container's own interface so the published port reaches it, and `-p
  127.0.0.1:` keeps the host side on loopback.
- **There is no stop step**: a step cannot run after `make all`, which the
  renderer writes last, and the runner is discarded when the job ends, taking
  the container with it. A test that needs a clean server starts its own
  namespace instead of restarting the container.
- **Add a database the same way** when the leg needs both: a second step in the
  same profile, under another container name and port.

## Private packages for the gate

A dependency on a private npm package on GitHub Packages needs a token for
every install, and the gate job holds none. One `run` step of `base`, `gate`
or a shard's profile may ask for it with `"packages_token": true`:

```json
{"name": "Install dependencies", "packages_token": true, "run": [
  "env \"pnpm_config_//npm.pkg.github.com/:_authToken=$GITHUB_PACKAGES_TOKEN\" pnpm install --frozen-lockfile"
]}
```

The renderer then writes `env: GITHUB_PACKAGES_TOKEN: ${{ secrets.GITHUB_TOKEN }}`
on that step and nowhere else, and `permissions: {contents: read, packages: read}`
on the gate job — on each `gate-shard` leg when sharded, never on another job
(`render_gate.py`); the `flake check` job never holds it, so with such a step
it skips, its summary line saying "private packages need a token this job never
holds" (`docs/pipeline.md` § Gate). `workflows.test.sh` accepts that widening and nothing near
it: the grant without the step, the step without the grant, a second holder,
another env key, `packages: write`, or the step after the gate's last run.

- **The install line is the project's.** pnpm 11.6 and later read a
  URL-scoped credential from `pnpm_config_//<host>/:_authToken` in the
  environment; the host is in the variable's name, so a repository cannot send
  the token elsewhere, and nothing is written to disk. A `${VAR}` in the
  project's own npm config file does not work: pnpm 11.5.3 and later ignore it
  there.
- **The repository must be granted the package** in the package's settings
  (Manage Actions access). `packages: read` asks for the scope and grants no
  package.
- **What it costs.** Any code in the gate job can obtain the token while the
  job runs — the pull request's own Makefile, read by `make -s gate-ready`
  before any toolchain step, an install script, a background process. It is
  read-only, `contents` and `packages`, and reads every package the repository
  was granted, not only the one the project needs. Do not turn it on in a
  public repository whose private packages must stay private: GitHub warns that
  forks may reach them.
- **Not covered**: Maestro's runners (`.maestro.yml`'s `gate.setup`) and the
  preview workflows need their own credential; so would a registry other than
  `npm.pkg.github.com`, or a personal access token, which are refused.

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
that renders its workflow before syncing meets the migration guard once the
template has moved, and only `--adopt-rendered` passes that guard, which
`/skeleton-sync` never does. It then skips steps 2, 5 and 6: its `Makefile`
already includes `skeleton.mk` and defines `PARALLEL`, and `AGENTS.md` § Setup's
per-clone lines are steps 5 and 6. It still owes steps 3 and 4 and the
`Makefile`'s gate targets. A copy carries no `.skeleton/lock`, so until its
first sync writes one, `make harness` checks only the rendered files and an edit
to a skeleton-owned file goes unnoticed (§ The lock and `--check`).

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
`bash .githooks/protected-branches.test.sh` verifies the branch guard alone.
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
  is given (below).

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
modules, of the selection (§ Modules) — and
keeps the skeleton's own Codex rules, locked, at
`.skeleton/upstream/.codex/rules/default.rules`.

`make harness` runs `.skeleton/sync --check`, which fails on any of these
changed here — the edit the next sync would silently revert:

- an owned file or the `AGENTS.md` block edited;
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
numbers from the `docs-check` it ships, the one owner, raised by the project's
signed `docs_check` derogation when it has one (§ Raising the `AGENTS.md`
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
`features apply`, staged like the schema migration and written with the rest. An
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
every module's files: a stored answer and a strong signal count with or without
one, and the rest get the catalogue's default.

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

**An off module's other files still ship.** Only its active files are withheld;
its scripts and docs, which nothing loads, are copied as before, and the sync
says how many owned and seeded files for each off module (a merged file is the
project's, with the skeleton's part merged in) (`module <slug> is off: <n> of its files
still ship, unused`), as `--preview` does, so delivered is never read as
installed.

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
off.

**A change to the catalogue, the module markers or this sync** needs a green
`make catalogue-profiles` run. It syncs a fresh project for each tested
profile, one after another, and runs its harness and doctor: every module on,
the defaults, core alone, each module with what it requires, and the defaults
again synced into a template copy of the checkout, answering `--retire` for
each module they turn off.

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
owned and read from the skeleton's commit. **This release's groups are
`agent-lane`, `pr-body-bilingual` and `gate-before-commit`.** `agent-lane` is
the autonomous lane's scripts, suites, workflows and seeded files, which Maestro
replaced; `pr-body-bilingual` is the eval scenario the recap format renamed, and
`gate-before-commit` the one `no-gate-on-commit` replaced when the gate moved
from every commit to once before ready. A project
holding any of them meets the refusal below, which names each group it needs.
For `agent-lane`, `docs/agent-loop.md` § Upgrading a synced project is the procedure,
including what to port into `.maestro.yml` before deleting a seeded list. The
same sync migrates `project.json` to schema v3 (§ Earlier schemas, migrated).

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
  `--adopt-rendered`, which needs the project's own `project.json` and names the
  file it adopted. A shallow skeleton clone
  cannot prove a file is a skeleton copy, and says so.
- **Schema v3 is one root, one runner label, one toolchain per leg.** The gate
  is one list of steps on one GitHub-hosted label (`runs_on`, but for the small jobs `gate.small_runs_on` moves); the only matrix
  is the shard split of `make all`, and every leg installs `base` and `gate`,
  plus its shard's own profile when it names one (§ A toolchain per shard). A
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
  (§ Restoring a toolchain cache in the gate).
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
--check`, which fails on any edit the next sync would silently revert.

## A harness suite reads no file the project owns

`make harness` runs in every project, so its suites test the skeleton's tools
against what the skeleton ships, never against a file the project fills in: a
seeded, rendered or merged file, or `AGENTS.md` § Project. A suite reads the
owned copy instead (`.skeleton/seeded/`, `.skeleton/templates/`), builds a
fixture of its own, passes what `sync --check` passes (the project's
`--lift`), narrows a scan of an owned directory to the files `.skeleton/lock`
names, or checks the skeleton's own shipped file
only where `.github/scripts/is-skeleton` says the tree is the skeleton. A
project's own file beside the owned ones, a suite under `.github/scripts/` or a
helper in `.githooks/`, is its own business.

The narrowing needs the lock. With `.skeleton/lock`, the scans of owned files
narrow to the lock's list. Without one — a template copy before its first
sync, which is supported — nothing separates the skeleton's files from the
project's inside an owned directory, so `.github/scripts/owned-files` refuses
(exit 3) outside the skeleton itself, and `skeleton-mk.test.sh`'s suite list,
`protected-branches.test.sh`'s x-bit check, `ruff-check` and `pipefail-pipes`
each skip with a printed `skip` line. Sync, or write the lock, to get those
checks back.
