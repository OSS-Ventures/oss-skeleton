# Onboarding a project onto Maestro

Maestro is the external orchestrator and publisher that builds a project's
`maestro:go` issues and opens their pull requests. Its source and its
infrastructure live in `OSS-Ventures/oss-maestro`. This doc is the procedure for
bringing **one new project** onto it. What the project's `.maestro.yml` holds,
and what the harness checks about it, is `docs/agent-loop.md`
§ `.maestro.yml` is the one source of the path lists.

**This doc follows oss-maestro, never the other way round**, and is updated as
Maestro runs teach it things; what the first runs taught is collected in
step 1.

## What is set up once, for every project

None of this is repeated for a new project, and a project's onboarding never
touches it:

- Temporal Cloud;
- Cloud SQL, its bootstrap and its migrations;
- the Cloud Run services;
- the GitHub App `oss-agent-lane`: its key, webhook, permissions and events;
- the seat tokens;
- the image build.

Seats, Temporal and the database are shared and never change per project.
**Caps and concurrency are per project**, read from that project's
`.maestro.yml`.

## Per new project, in order

Each step depends on the one before it. Do them in this order.

### 1. The repository — the project owner

- **Fill in `.maestro.yml` at the repository root, on the default branch.**
  The skeleton seeds the template. Every `<…>` value is a placeholder:
  - `project`: must match `^[a-z]([a-z0-9-]{0,17}[a-z0-9])?$` — lowercase
    letters, digits and dashes, starting with a letter, ending with a letter
    or a digit, at most 19 characters — and must not be `ubuntu`. Maestro's
    loader enforces it; the length keeps the sandbox service account,
    `maestro-sb-<project>`, within its name limit.
  - `repo`: `owner/name` on GitHub.
  - `image_family`: **exactly `maestro-sandbox-<project>`**, which Maestro's
    loader also enforces. The bake trigger in step 5 builds that family, and
    admission pins its newest image.
  - `claude_code_version`, `workdir`, the gate's `setup` and its machine.
  - `write_paths`, `deny_paths` (which keeps `.maestro.yml` itself),
    `add_only_paths`, `publish_checks` and `epic` (`enabled: true`, with
    `integrator_paths`). The path lists are the one copy: `make harness` holds
    the filled file to what Maestro and the write boundary need
    (`docs/agent-loop.md` § `.maestro.yml` is the one source of the path lists).
  - `prompt_profile`: the template ships `generic`, Maestro's step prompts with
    one project-agnostic paragraph on how to test, lint and migrate. Leave the
    key empty only for Maestro's default layout, a `front-end/` and a
    `back-end/` directory (Go and npm). A synced project keeps its own file.
- **Run `make doctor`.** Once `project` is filled in, it prints every
  problem the default run reports as a `✗` and fails on it (an empty
  `write_paths`, which Maestro refuses, and epics left off among them), and
  names an empty `epic.integrator_paths` or `ui_paths` with a `·` — the
  settings that load fine and stay silent until a run needs them.
- **Validate it with Maestro's own loader**, from an oss-maestro checkout:

  ```bash
  go run ./cmd/maestro-config validate <path-to-project>/.maestro.yml
  ```

  `make harness` and `make doctor` run a check of their own
  (`maestro-config-check`): the file against the shape of the vendored schema,
  `.skeleton/maestro/schema.json`, plus the consistency rules the schema cannot
  say. The schema's own description lists the rules it leaves out, so this
  command stays the full check: it is the one that runs Maestro's loader. An unknown key of a known block
  is an advisory when it is more than two edits from every key there, and a typo
  that fails when it is closer; a far one passes the harness, and the loader decides.
  `how_to_test_path`, when set, is checked as a literal relative file, and
  `make doctor` says with a `·` line when that file, or the default
  `.github/agent-how-to-test`, is absent from the tree.
- **Create the `maestro:go` label.** It is the one authorisation to build an
  issue.

#### What the first runs taught

What the first Maestro runs showed, each a setting the project owner makes in
`.maestro.yml` or in the project:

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
- **Size the machines against the project's quota.** Every VM a run holds at
  once draws on the project's Compute Engine vCPU quota: the gate's
  (`steps.gate.machine`), QA's once enabled (`steps.qa.machine`), and the
  implement, review, referee and resolve machines beside them, times
  `caps.concurrent_runs`. A total over the quota makes runs queue or fail to
  start. On the first runs, as reported and not measured here, a 16-vCPU gate
  took about 4 to 6 minutes; most of that is the project's own `make all`, so
  time yours before sizing on it. The quota is per machine family and region: a
  family whose quota fits one 16-vCPU machine stalls the second step that asks
  for one while the first is still being deleted. Pick a family with headroom
  for a whole wave, and say why in a comment beside the machine type.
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

#### What Maestro refuses, drafts and waits on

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
  one (the vendored fixture `issue/tests-to-land-missing`). The skeleton's rule
  is stricter: a behaviour lot or a bug-fix lot still names its cases there
  (`AGENTS.md` § TDD), and only a mechanical or docs-only lot may omit it,
  unless it changes untested code, which owes a characterization test. An
  epic body with a Reproduction heading (`##` to `####`, any case) that has
  content is refused: it
  belongs on the lot that fixes the bug.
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
     on a `maestro/` branch is theirs: its branch is `maestro/<project>-<n>-<attempt>` (the project is `.maestro.yml`'s), or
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

#### No file holds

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
  `.maestro.yml` and refuses a key it does not know: on a Maestro older than the
  vendored schema, remove the `merge` block.

**Rolling it back is the human's call**, per project: set `hold_files` back to
`true` (or remove the line, the default) when, over the window, either rate is
over its limit.

| | Rate 1, failed resolutions | Rate 2, drafts after a resync |
| - | - | - |
| Counted | each `resolve` step of the project's runs | each published run of the project that a resync reopened |
| Failed | an attempt that did not end ok, or the run's latest resolution ending in a failed resync or a draft | the run ends with a draft cause |
| Limit | above 10% | above 5% |

- **The source**: `maestro-metrics autonomy -days 7 -project <project>`, run
  by an oss-maestro operator, whose "Conflict resolutions" section prints each
  rate and its count, flagged `ROLLBACK` over its limit
  (`cmd/maestro-metrics/conflicts.go`, over the views `conflict_resolutions`
  and `resync_drafts` of Maestro's migration 30). Pass `-days 7`: the command's
  default window is 14 days.
- **The window** is the last 7 days; **the denominator** is the count printed
  beside the rate: the resolve steps for rate 1, the resynced runs for rate 2.
- **Read the denominator with the flag.** Maestro flags at any count, so below
  20 in it a single failure can put a rate over its limit: the human reads the
  failed runs before deciding, and no flag goes unread. At 20 or more the flag is
  the signal. A low-volume project is never silenced by a floor.
- **The scope** is one project: rates are never pooled across projects.
- **What it cannot see**: only the latest outcome of a run counts, and a draft
  set before the resync and kept counts as a draft after it.

#### Skipping CI on what Maestro's gate already passed

**Not available today: Maestro posts no `maestro/gate` check.** Its publisher
no longer has the route that posted it, and its GitHub App holds `Checks:
Read-only`, because a step's own code on the build machine could forge a green
one (reported by Maestro's own session from its code, and matched by a
downstream project that found no such check run or status on Maestro pull
request heads; not observed from this repository). Until Maestro posts it
again, a project does not set `gate.skip_when_checked_by` for Maestro: a pull
request Maestro builds runs `make harness` and `make all` in CI when it is
marked ready, and the one proof left is the local attestation
(`gate.skip_when_attested`, `docs/project-json.md` § Trusting a gate already run on the
head). An `app_id` set anyway skips nothing: an absent check is no proof.

What the switch does, for the day the check returns or for another app that
posts one: Maestro's gate runs `make all` before it publishes, and
`gate.skip_when_checked_by` in `.skeleton/project.json` takes
`{"app_id": <the GitHub App's id>, "check": "maestro/gate"}`; a pull request
head carrying a green check run of that name from that app then skips
`make harness` and `make all`. The app id is the project's own to supply, from
its Maestro and GitHub App configuration: this repository does not know it, and
ships no value.

- **Experimental.** `gate-verdict` is unvalidated on real GitHub until a
  downstream canary has seen each acceptance and refusal; no check-run case has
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

**Beside the tags-only mode** (`release_tags.skip_pull_requests`, `docs/release-tags.md`
§ Tags only, with a merge lock), `gate.yml` runs on no pull request, so the
renderer refuses `gate.skip_when_checked_by` beside the key, and
`maestro-config-check` refuses `merge.mode: queue`: the queue lands only on
check runs, by a merge commit no `skeleton/local-gate` status covers. `merge.mode: direct`
(with `maestro:go` and `maestro:merge` both given) is in this skeleton's
contract. What Maestro's session reported, deployed but not observed from
here: its publisher posts that status after its own gate, on a head it still
finds to be the pull request's. Until a project has seen Maestro post the status, a Maestro pull request
nobody pushed to merges by the administrator bypass; one a human pushed to
goes to the on-demand run (`docs/release-tags.md`, § Tags only, with a merge
lock).

### 2. The GitHub App

Add the repository to the `oss-agent-lane` installation: organisation
settings → Installations → `oss-agent-lane` → Configure → select the
repository. **Maestro receives no webhook and mints no token for a repository
until it is selected there.**

In the tags-only mode (`docs/release-tags.md` § Tags only, with a merge lock)
the installation also needs "Commit statuses: write", granted by hand and
accepted per installation; until then a post gets a 403 (documented, not
observed).

### 3. Cloud Build

Add the repository to the Google Cloud Build GitHub App installation. Then
connect it in Cloud Build → Repositories → 1st gen, region `europe-west1`.
**Never create a trigger by hand**: step 4 declares them, and a hand-made
trigger is a resource Terraform does not know about (`AGENTS.md`
§ Infrastructure — Terraform, no exceptions).

### 4. Terraform, in oss-maestro

One pull request to oss-maestro, with the plan shown in it, then the apply:

- `terraform/sandbox`, `var.projects`: the sandbox service account
  `maestro-sb-<project>` and its template.
- `terraform/platform`, `var.bakes`: the bake triggers and their scheduler,
  the checkpoint bucket and its KMS key, and `MAESTRO_REPOS`, the list that
  lets the publisher serve the repository.

**Apply `sandbox` first, then `platform`.** The platform resources refer to
what the sandbox apply creates.

### 5. The first bake

Run the bake of `maestro-sandbox-<project>` through its trigger before the
first run. Admission pins the newest image of the family, so a project with
no baked image has nothing to run on.

### 6. A smoke test

Open a throwaway issue and write it **in full before** adding `maestro:go`.
The body is frozen when the label lands, so an edit made afterwards is never
read. The issue follows the brief that `docs/agent-loop.md` § The contract a brief and
a run are held to describes.
