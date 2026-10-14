# Onboarding a project onto Maestro

Maestro is the external orchestrator and publisher that replaces the agent
lane for a project that adopts it. Its source and its infrastructure live in
`OSS-Ventures/oss-maestro`. This doc is the procedure for bringing **one new
project** onto it. What the project's `.maestro.yml` holds, and how the
harness keeps it equal to the lane's lists, is `docs/agent-loop.md` § An
external publisher: `.maestro.yml`.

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
    `integrator_paths` mirroring `.github/agent-integrator-paths`). The path
    lists mirror the lane's lists, and `make harness` fails until they match
    (`docs/agent-loop.md` § An external publisher: `.maestro.yml`).
- **Run `make doctor`.** Once `project` is filled in, it fails on an empty
  `write_paths`, which Maestro refuses, and names an empty
  `epic.integrator_paths` or `ui_paths` and epics left off — the settings that
  load fine and stay silent until a run needs them.
- **Validate it with Maestro's own loader**, from an oss-maestro checkout:

  ```bash
  go run ./cmd/maestro-config validate <path-to-project>/.maestro.yml
  ```

  `make harness` checks the lists against the lane's lists; only this
  command checks the file against the schema Maestro will actually load.
- **Create the `maestro:go` label.** It is Maestro's equivalent of the lane's
  `agent:go`.

#### What the first runs taught

Three things the first Maestro runs showed, each a setting the project owner
makes in `.maestro.yml` or in the project:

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
  implement, review and referee machines beside them, times
  `caps.concurrent_runs`. A total over the quota makes runs queue or fail to
  start. On the first runs, as reported and not measured here, a 16-vCPU gate
  took about 4 to 6 minutes; most of that is the project's own `make all`, so
  time yours before sizing on it.

### 2. The GitHub App

Add the repository to the `oss-agent-lane` installation: organisation
settings → Installations → `oss-agent-lane` → Configure → select the
repository. **Maestro receives no webhook and mints no token for a repository
until it is selected there.**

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
read. The issue follows the same brief as a lane issue (`AGENTS.md` § An
`agent:go` issue is a lot brief, plus its tests).
