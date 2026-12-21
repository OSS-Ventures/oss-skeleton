# `project.json` and the CI reference

This is `.skeleton/project.json` field by field and the CI reference the sync
renders from it: the shards, the cheaper pull request runs, the gate's caches,
the ceilings and the delivery sizes. The sync itself, what it writes and
refuses, is in `docs/sync.md`.

## Start here

A new project needs `toolchain`, and `release_tags` only for tags-only mode. Edit the file in
place and keep the `features` block the sync wrote (`docs/sync.md`). Pull request
mode starts from the seed the sync writes, which is this file beside `features`; fill `base` with
the steps that install the project's toolchain (one real step shown, an edit of the seed):

```json
{"version": 3,
 "toolchain": {"profiles": {"base": [
   {"name": "Set up Node", "uses": "actions/setup-node", "sha": "<40 hex>", "tag": "v4.4.0",
    "with": {"node-version": "22"}}]}},
 "gate": {"cancel_superseded_pr_runs": true, "skip_draft_gate": true}}
```

The two `gate` switches stay in pull request mode and are deleted at the tags-only cutover (the
tags-only mode refuses them). A fuller example, with shards and profiles, is in
§ A toolchain per shard.

Tags-only mode (CI runs on a release tag, a pull request merges on the
`skeleton/local-gate` status): the same fields plus a `release_tags` block with
`skip_pull_requests`, and none of the `gate` switches that mode refuses. Add it
only at the cutover step of `docs/release-tags.md` § Tags only, with a merge lock,
never first:

```json
{"version": 3, "toolchain": {"profiles": {"base": []}},
 "release_tags": {"workflow": ".github/workflows/gate.yml", "kinds": ["production"],
                  "required_jobs": ["tag verdict"], "skip_default_branch_push": true,
                  "skip_pull_requests": true}}
```

Then `make skeleton-render`. Everything else is reference, below.

## `project.json`

Schema v3 is the header of `.skeleton/render`: a `toolchain.profiles` object —
`base`, required, and `gate`, optional, each a list of typed steps, a `run` list
of shell lines or a `uses` action pinned by SHA with its tag — and optional
keys: `runs_on` and `shards` (§ Runners and shards), the `gate` switches and
`skip_paths` (§ Cheaper pull request runs), `gate.cache` (§ Restoring a toolchain
cache in the gate), the `release_tags` block (rendered into `gate.yml`'s `push` trigger, its `tag verdict` job and its cache save condition, and with `skip_pull_requests` out of its `pull_request` trigger and its flake check job: `docs/release-tags.md`), and the `action_pins`, `delivery`, `overrides` and `features` blocks, validated and never rendered (§ `project.json`, field by field). Nothing else is
a key of the file. A hand edit of the rendered workflow fails `make harness`,
which re-renders and compares, and the next sync would overwrite it anyway.
`.skeleton/` is in the write boundary's deny core, so a Maestro run never edits
the config the workflow is rendered from.

### Earlier schemas, refused

A `version` 1 or 2 file is refused wherever the config is read (`render`, its
`validate` and `migrate`, `make skeleton-render`, `make doctor`, the sync, its
preview and `--check`, `--adopt-rendered`), by one check in the renderer, before
anything is written. The message is the hand edit; no skeleton commit has to be
hopped through:

- **v2**: set `version` to 3. Nothing else changes: v3 only adds optional keys.
- **v1**: delete the top-level `command_permissions`, and the profiles
  `implementer`, `opencode` and `referee` from `toolchain.profiles` (the retired
  agent lane's keys), then set `version` to 3. A `final` or `fallback` profile or an unknown
  key is refused by name either way.
- **Any other value** (`"2"`, `2.0`, `true`, `0`, `4`) is "`version` must be the
  integer 3".
- **A v3 file comes back byte for byte** from
  `.skeleton/render migrate --config .skeleton/project.json`, which is the
  sync's v3 validator, with an empty stderr; one that does not validate exits 2.
  `make doctor` prints the refusal as a `✗` line and fails.

## `project.json`, field by field

`.skeleton/render` refuses every key this table does not list, at every level
(`_refuse_unknown`), so it is the whole schema. Keys are JSON paths; a step is
described in its own rows below the profiles.

| Key | Type | Required | Renders into | Meaning |
| --- | ---- | -------- | ------------ | ------- |
| `version` | integer, `3` | yes | nothing | `SCHEMA_VERSION`; a v1 or v2 file is refused with its hand edit (§ Earlier schemas, refused), any other value is refused |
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
| `gate.small_runs_on` | string | no, default absent | `runs-on:` of the `gate decision`, `action pins`, `tested tree`, `tag verdict` (with `release_tags`) and (with `shards`) aggregator jobs, and a `timeout-minutes` of 10 on the last two (`gate.timeouts.action_pins` replaces the 10 for `action pins`) | exactly `ubuntu-slim`, which `runs_on` never accepts: GitHub's one-CPU runner at about a third of the price per minute, for jobs of about a minute that need only bash, git, gh, jq and python3 (`tag verdict` also needs `make`, for `make -s gate-ready`, and `mktemp` and `awk`; that it finds them on this runner is unproven until a real tag run). `make harness` (it runs `harness-linux`, which needs Docker), the `make all` job and `flake check` stay on `runs_on`. **Experimental:** the image, its 15-minute limit and its unprivileged container are read from GitHub's documentation, and the first run of a project that sets it is the one to watch. `close-done-issues.yml` is not rendered: it runs on `ubuntu-slim` in every project, whatever this key says (one `python3` and `gh` step under a 5-minute timeout, inside that runner's 15 minutes) |
| `gate.timeouts` | object | no, default absent | a `timeout-minutes` on the `make harness` job, the `make all` job (the `gate` job, or each `gate-shard` leg) and the `action pins` job | optional integer keys `harness`, `make_all` and `action_pins`, each a number of minutes from 1 to 360 (GitHub's maximum; a boolean, a float, a string or an unknown key is refused); a key left out, or no object, renders no `timeout-minutes` and the file is byte-identical to before. No default is imposed: a hung job otherwise runs for GitHub's 360 minutes, and each project chooses from its own measured run times (a timed-out job concludes failure, so the required check goes red and the tested-tree recorder records nothing). With `small_runs_on` set `action_pins` is at most 15, the slim runner's limit. The shard aggregator, `gate decision`, the recorder and `flake check` take none: the structural guard refuses one there |
| `gate.skip_when_checked_by` | object | no, default absent | the `gate decision` job's pull request half, with `checks: read` | **experimental.** a pull request head carrying a green check run of one GitHub App skips `make harness` and `make all`; exactly `app_id` and `check`, any other key refused: § Trusting a gate already run on the head |
| `gate.skip_when_checked_by.app_id` | integer | yes, with the object | the verdict's `VERDICT_APP_ID` | the GitHub App's numeric id, from 1 to 2147483647 (`MAX_APP_ID`); never a boolean, a float, a string or the app's name |
| `gate.skip_when_checked_by.check` | string | yes, with the object | the verdict's `VERDICT_APP_CHECK` | the name of the check run that app posts on a head: `CHECK_NAME_RE`, a letter or digit then letters, digits, spaces and `._/()-`, at most `MAX_CHECK_NAME_LENGTH` (100) characters, no trailing space |
| `gate.skip_when_attested` | boolean | no, default `false` | the same job, with `statuses: read` and `VERDICT_ATTEST` | **experimental.** a head carrying the status `skeleton/local-gate`, posted by a developer who can write, skips the same two jobs. Refused without `skip_draft_gate`: § Trusting a gate already run on the head |
| `gate.route_harness` | boolean | no, default `false` | a router step, `fetch-depth: 2` and the `if` of the install and run steps of the `harness` job, and a `make harness-docs` step | a change touching no harness input runs the doc checks when it changes a doc and nothing otherwise; any doubt runs the whole harness: § Routing the harness |
| `gate.harness_inputs` | list of globs | no, default `[]` | the verdict's `VERDICT_EXTRA_INPUTS`, and the classifier's reading of `project.json` | paths that count as harness inputs besides the defaults; at most `MAX_HARNESS_INPUTS` (32), the `skip_paths` grammar with protected roots accepted, no repeats; refused when none of `route_harness`, `skip_when_checked_by` and `skip_when_attested` is set: § Routing the harness |
| `toolchain` | object | yes | — | holds `profiles` and nothing else |
| `toolchain.profiles` | object | yes | — | steps per profile; the keys are `PROFILES` and the profiles shards name, and `final`, `fallback`, `implementer`, `opencode` or `referee` is refused by name (`RETIRED_PROFILES`) |
| `toolchain.profiles.base` | list of steps | yes (may be `[]`) | `gate.yml`'s `gate` job | installs what the gate needs, ahead of `gate`'s own steps. Its steps, like `gate`'s, are skipped until the gate is filled (`ROLE_IF`, keyed by role). A step that moves the workspace's own checkout fails the on-demand run (§ What `make skeleton-render` writes). |
| `toolchain.profiles.gate` | list of steps | no | `gate.yml`'s `gate` job | what `make all` needs beyond `base`; its steps are skipped until the gate is filled (`ROLE_IF`). Every profile may cache nothing. A database for the tests goes here: § A database for the gate |
| `toolchain.profiles.<profile>` | list of steps | only when a shard names it | the `gate-shard` legs of the shards naming it | a shard's own toolchain, named like a shard (`SHARD_NAME_RE`); the same step rules as `gate`, no cache either. One no shard names would render nowhere, so it is refused as an unknown key. § A toolchain per shard |
| a run step: `run` | list of strings | yes | a `run: \|` block scalar | the shell lines, one per element; the first is non-empty and does not start with a space |
| a run step: `cwd` | relative path | no | `working-directory:` | segments of `[A-Za-z0-9._-]`, never `.` or `..` |
| a run step: `packages_token` | `true` | no | the step's `env: GITHUB_PACKAGES_TOKEN`, and `packages: read` on the gate job | the one step that may read GitHub Packages; one step at most, run steps only: § Private packages for the gate |
| a uses step: `uses` | `owner/repo[/path]` | yes | `uses: <uses>@<sha> # <tag>` | a repository action; never `./` or `docker://` |
| a uses step: `sha` | 40 lowercase hex | yes | the pin after `@` | the commit the action is pinned to (`SHA_RE`); how to get one is below |
| a uses step: `tag` | string | yes | the `# <tag>` comment | the tag that `sha` is, for `make check-actions` to resolve (`TAG_RE`); write the exact release (`v4.2.2`), not a bare major (`v4`) once an exact release exists: the check refuses it |
| a uses step: `with` | object of strings | no | `with:`, keys sorted | the action's inputs; keys match `WITH_KEY_RE`, no two differing only by letter case |
| a step: `name` | non-empty string | no | `name:` | either kind of step |
| `action_pins` | object | no | nothing: read by `verify-action-pins.sh` | `accepted_unverifiable`, a list (empty allowed) of `{org, accepted_by, accepted_on, reason}`: `org` a GitHub owner name, unique ignoring case; `accepted_by` and `reason` non-blank; `accepted_on` a real `YYYY-MM-DD`; any other key refused. `.skeleton/render_pins.py` is the one validator and reader; § Getting a `uses` SHA says what an entry accepts |
| `docs_check` | retired | no | nothing | refused by name: delete the block (§ The `AGENTS.md` ceilings) |
| `preview` | retired | no | nothing | refused by name: delete the block, and the `previews` answer from `features` if it holds one; the `previews` module moved to Maestro (the skeleton decision 2026-11-25-previews-removed) |
| `delivery` | object | no | nothing: read by `/specify` and `spec-check` through `render_delivery.py --limits` | the size limits of a delivery unit, every key optional: `min_implement_minutes` (default 45), `max_implement_minutes` (90), integers with `0 <= min < max <= 120`; `max_production_lines` (1000) and `max_risk_production_lines` (400), integers from 50 to 2000, the risk one at most the other. A boolean, string or float is refused, and any other key. § Sizing a delivery unit |
| `overrides` | object | no | nothing: read through `render_overrides.py` | the settings a project may change from the skeleton's own choice, each key optional (`render_overrides.py --keys` lists them); any other key is refused, naming it. § The overrides block |
| `release_tags` | object | no | `gate.yml`'s `push` trigger (`tags:` from `kinds`, `branches: [main]` unless `skip_default_branch_push`), a last job `tag verdict`, a cache save a tag's run never meets, and with `skip_pull_requests` no `pull_request` trigger and no flake check job | exactly the seven keys below, any other refused; `skip_pull_requests` needs `skip_default_branch_push` and is refused beside eight gate keys; refused beside `gate.skip_make_all_job` and `gate.skip_tested_tree`; validated whatever the `release-tags` answer; `.skeleton/render_tags.py` is the one validator and reader: `docs/release-tags.md` § The `release_tags` block |
| `release_tags.workflow` | string | yes | nothing: read by `ci-tag` | the workflow whose `required_jobs` make the verdict with gate.yml's `tag verdict`: `.github/workflows/<name>.yml` or `.yaml`, directly in that directory, opening with a letter or digit, at most 64 characters before the extension |
| `release_tags.kinds` | list of strings | yes | the `tags:` filters, in the order staging, preprod, production | at least one, each a kind of `KINDS`, none twice |
| `release_tags.required_jobs` | list of strings | yes | nothing: read by `ci-tag` | 1 to 64 unique job names as the jobs API reports them, each 1 to 100 characters, no space at either end, no `${{`, no control character; must hold `tag verdict` when `workflow` is `.github/workflows/gate.yml` |
| `release_tags.skip_default_branch_push` | boolean | no, default `false` | `branches: [main]` left out of the `push` trigger | a push of `main` runs nothing in `gate.yml`, which then saves no `gate.cache` |
| `release_tags.skip_pull_requests` | boolean | no, default `false` | with `true`, `gate.yml` holds `on.push.tags` alone: no `pull_request` trigger, no `flake check` job, no `concurrency`, `decide` or `tested tree`, and its harness and gate checkouts take no `fetch-depth`, so a project command that reads history on a tag sees a depth-1 checkout; the `push` comment says a tag's run is its only run; with `false` or absent, today's bytes | `true` needs `skip_default_branch_push: true`; refused beside `gate.skip_when_attested`, `skip_when_checked_by`, `route_harness`, `skip_paths`, `skip_flake_check_job`, `cancel_superseded_pr_runs`, `skip_draft_gate` and `cache`, each named with its reason. A project sets the key only by the adoption steps of `docs/release-tags.md`: the sync that renders it removes every pull request run of `gate.yml`, while a repository that still requires `make all`, `make harness` and `action pins` would leave every pull request pending, since nothing posts those checks any more |
| `release_tags.on_demand_packages_token` | boolean | no, default `false` | with `true`, in `gate-on-demand.yml` alone: `packages: read` on the `gate` job (each `gate-shard` leg), `env: GITHUB_PACKAGES_TOKEN: ${{ secrets.GITHUB_TOKEN }}` on the one `packages_token` step, and no private-packages refusal in the readiness step; `gate-on-demand resolve` then refuses a fork's head; with `false` or absent, every job of the workflow renders as before | `true` needs `skip_pull_requests: true` and a toolchain step with `packages_token`. The project's written acceptance that the whole on-demand gate job can obtain the token: `docs/release-tags.md` § Private packages in the on-demand run |
| `release_tags.skip_on_demand_flake_check` | boolean | no, default `false` | with `true`, in `gate-on-demand.yml` alone: no step runs `make flake-check`, one step on the flake check's condition prints that it was not run; the checkout is unchanged; `local-gate` still runs the flake check; with `false` or absent, the workflow renders byte-for-byte as before | `true` needs `skip_pull_requests: true`. The project's written acceptance that a pull request gated on demand gets the status with no flake check, for a project where no leg can run its whole `test-changed`: `docs/release-tags.md` § No flake check in the on-demand run |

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
  to tell a filled `project.json` from a placeholder. It says nothing in the
  skeleton itself, whose gate is `harness-linux` through `.skeleton/self.mk`.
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
any workflow on the current branch, whatever its status, so a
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
  hands the harness checks to the harness job (`docs/pipeline.md` § Gate), so a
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
- **Maestro drafts pull requests** in some outcomes (`docs/agent-loop.md` § What Maestro refuses, drafts and waits on); with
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

The seed, `.skeleton/seeded/project.json`, leaves `skip_tested_tree` out (a first import, or a
template copy's first sync starts from it), since `release_tags` is refused beside it: a project that
wants it adds it by hand and sets the variable in the repository's Settings, after two or three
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
- **The rendered header comment** of `gate.yml` is static template text: it
  names the rendered `on:` block as the only source of the trigger, whatever the
  switches say. This section is the reference.
- **In this repository** every added path counts as a harness input: a suite
  adds an untracked file no manifest entry covers (`sync-paths.test.sh`), and another
  reads any `**/.githooks/pre-commit.local`. That is harmless while this
  skeleton keeps `route_harness`, `skip_when_checked_by` and `skip_when_attested`
  off, and a retired owned doc added back later would route `docs`.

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
  Maestro posts no such check today (`docs/agent-loop.md` § Skipping CI on what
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
(`docs/agent-loop.md` § Skipping CI on what Maestro's gate already passed).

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
  attestation would then stand for a gate that ran no harness, and a green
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
  Under its locks it checks again, then, in the tags-only mode only, runs `make flake-check` on the tests the pull request adds or changes (base: HEAD's merge-base with `SKELETON_FLAKE_BASE`, a full commit id `land` sets to the pull request's base, else with `origin/HEAD` when it resolves, else `origin/main`; none found, an invalid id or a base equal to `HEAD` is `cannot tell`, code `git`; a pass leaves `<git common dir>/skeleton-flake-check/<tree>-<base>`, which `recorded` needs beside `make all`'s record, so a tree only a plain `make all` recorded answers `fresh` and runs the flake check alone; a `make flake-ready` that refuses skips it with a notice; a red one is `red`, exit 3, before `make all`, so nothing is recorded), then runs plain `make all`, no variable and no
  flag, which records the tree through `ATTEST_WHOLE_GATE` and `gate-attest`, and
  reports whether that record exists: 0 recorded (post it), 1 skip, 2 cannot
  tell, 3 `make all` failed (or, in the tags-only mode, the flake check did), 4 it passed and recorded nothing (the tree or `HEAD`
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
toolchain is missing for a job that never runs. Never turn it on in the seed: it is
copied into every project, and on, a new project's `make all` would stay off even
after it fills its placeholders. The skeleton's own `project.json` is its own
configuration and is not a project's seed (`docs/sync.md` § Who owns each file).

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
every harness file); and any `*.mk`, `*.tf`, `*.tf.json`, `*.tofu` or `*.tofu.json`, since
`allowlist-reach --check` reads every Terraform and OpenTofu root, nested repositories included. A path
outside printable ASCII or not normalised is an input. Matching is ASCII
case-folded. `gate.harness_inputs` adds to it: at most 32 globs in the
`skip_paths` grammar (a literal first segment, anchored, no repeat), protected
roots accepted since each is an input already, and refused when none of
`route_harness`, `skip_when_checked_by` and `skip_when_attested` is set, as
nothing would read it. An extra, from `project.json` or the verdict's
`VERDICT_EXTRA_INPUTS`, is validated like `skip_paths`, and an invalid one, or an
empty list of paths on stdin, makes the classifier exit 2, which every caller
reads as an input.

**What a cut saves.** In a project the harness is the project check and the suites the
project appended (`docs/sync.md` § A harness suite reads no file the project owns): the
skeleton's own test suites run upstream only. A `none` or `docs` scope therefore skips little
unless the project's own suites are heavy, and the switches stay for exactly those suites;
`route_harness`, `harness_inputs` and the `harness-route` record are unchanged.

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
        uses: actions/cache/restore@55cc8345863c7cc4c66a329aec7e433d2d1c52a9 # v6.1.0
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
        uses: actions/cache/save@55cc8345863c7cc4c66a329aec7e433d2d1c52a9 # v6.1.0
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
  off (`docs/sync.md` § The bounds).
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

Write the exact release tag (`# v4.2.2`), never a major alone (`# v4`): a major
tag moves at each release, and the check refuses one whenever the repository also
has a more exact release (a tag starting `v4.`), found with one
`git/matching-refs/tags/v4.` call. An action that only ever tags majors (`v23`)
has none, so its major passes. With no resolver nothing is compared, and shape
alone refuses nothing.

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
only — a branch, or a major tag that has a more exact release (`@v4`), is refused — and a flow-style or quoted line, or one whose
comment mentions `uses`, is left for you to pin by hand. It exits non-zero while
anything stays unpinned or unchecked.

### The `AGENTS.md` ceilings

`docs-check` holds `AGENTS.md` to three byte budgets (`docs/instructions.md`
§ Who reads `AGENTS.md`, and why it stays lean): `ROOT_MAX` 32768 for the whole
root file, `BLOCK_MAX` 16000 for the skeleton block, and `OUTSIDE_MAX` 16768
(`ROOT_MAX - BLOCK_MAX`) for the bytes outside the markers, § Project in a
project. They are literals, owned by `.claude/bin/docs-check` and mirrored by
`.skeleton/render_docs.py --defaults`; no `project.json` key moves them.

- **The signed `docs_check` exception is retired.** A `project.json` still
  holding the block is refused by `.skeleton/render` (so by `render validate`,
  the sync and its `--preview`, and `make doctor`) with one line, naming the key
  and the hand edit: delete the `docs_check` block, nothing else changes. A
  version 2 file holding it gets the version message first.
- **A project over a ceiling moves detail into docs.** The remedy for a § Project
  past `OUTSIDE_MAX` is a project doc § Project lists, never a raised limit;
  raising a ceiling needs its own ticket in the skeleton.
- **The sync's budget lines** (`docs/sync.md` § What a sync says) measure against
  the same ceilings, read through the `render_docs.py` the sync ships.
- **`project_doc_max_bytes` has one reader**, `render_docs.py --codex-cap`,
  which `docs-check` and `instruction-sizes.py` both call: a TOML decimal integer, `_`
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

### The overrides block

The optional `overrides` block of `project.json` holds the few settings a project may
change from the skeleton's own choice. It is validated and never rendered, and every
key is optional: an absent key, or an absent block, takes the key's default. Each value
is a string among the key's allowed values; a key outside the list is refused, and so
is a value outside its list, each refusal naming the key (``overrides.<key>: `<value>`
is not one of ...``). **`render_overrides.py` is the one validator and the one reader**,
and holds the keys; no other code spells them. It takes exactly one mode:

```bash
python3 -I .skeleton/render_overrides.py --get <key> <project.json>
python3 -I .skeleton/render_overrides.py --bound <project.json>
python3 -I .skeleton/render_overrides.py --keys
```

- `--get` prints the key's value, or its default when the file or the block is absent.
  A key the reader does not know exits 2 and is named.
- `--bound` prints, sorted and one per line, the ledger rule of every key that has one
  and whose value is not its default.
- `--keys` prints one line per key, sorted: `<key>`, its default, its values joined by
  `,` and its rule (`-` for none), separated by tabs. It reads no file. It is the list
  of keys and their values, so a new key needs no edit here.

A file that does not parse, a block that does not validate, a block in a file whose
`version` is not 3 and a usage error exit 2, with the problem on stderr behind
`render_overrides: ` and nothing on stdout. Each consumer documents what it does when
the reader refuses.

#### `recap`

`fr` (the default) or `off`, bound to the rule `pr-body-recap-three-sections`. `off`
turns the French recap check off: `recap.py` prints `recap: off in
.skeleton/project.json, nothing checked` and exits 0, reading the `project.json` of the
checkout that holds it, and `spec-check` skips the recap checks, reading the file at the
commit it audits, never the working tree. The sync refuses `off` unless § Project's Rule
overrides names `pr-body-recap-three-sections` (`docs/instructions.md` § Overriding a
rule). When the block does not validate, both keep checking and warn
`recap-policy-invalid`, naming the file, never a temporary path.

### What `make skeleton-render` writes

It rewrites `.github/workflows/gate.yml` and `.github/workflows/gate-on-demand.yml`
in full, each from its template in `.skeleton/templates/` and this file. A hand
edit of either is lost the next time it runs, and fails `make harness` until then. The change goes in `project.json`,
followed by `make skeleton-render`, and `project.json` and the rendered workflows are committed together.
A project whose `Makefile` does not include `skeleton.mk` has no
`skeleton-render` target of its own: run `make -f skeleton.mk skeleton-render`.

A profile step that leaves the workspace root on another commit than the pull request's head fails the on-demand run: the tested-commit check runs after the toolchain steps. That is an `actions/checkout` with no `path` (with no `ref` it takes the default branch's commit on a dispatch), or a `run` step that checks out another commit. A checkout of another repository under its own `path` leaves the workspace root alone and passes.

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
- **The on-demand run** (`gate-on-demand.yml`) holds the token only with
  `release_tags.on_demand_packages_token: true`, which the project sets in
  writing: the same step and the same job grant, never a pull request from a
  fork (`docs/release-tags.md` § Private packages in the on-demand run).
- **Not covered**: Maestro's runners (`.maestro.yml`'s `gate.setup`) need their own credential; so would a registry other than
  `npm.pkg.github.com`, or a personal access token, which are refused.
