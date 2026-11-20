# Per-PR previews

> **Deprecated.** The `previews` module moves to Maestro, which will run previews itself. Nothing here changes today, and a project that has the module on keeps working and is not asked again; do not turn it on in a new project.

A **preview** is a throwaway copy of a project's services for one pull request:
one Cloud Run service per entry of `preview.services`, a Neon database branch
made from a hand-prepared base, and a comment on the pull request that lists the
URLs. The base holds demo data by default; a project may opt into a copy of
staging data instead (`preview.data`, § Copy-staging data: an accepted risk). A
preview exists for as long as the pull request is open and is deleted when the
pull request closes. Previews are off until a project turns them on (§ Setup and
first apply), and they cover Cloud Run services only.

Everything here is the skeleton's: the three workflows
(`.github/workflows/preview-build.yml`, `preview-deploy.yml`,
`preview-lifecycle.yml`), the Terraform module `terraform/modules/preview/`, and
the `preview` block of `.skeleton/project.json`, which
`.skeleton/render_preview.py` validates and never renders. A project edits none
of the first two; it fills in the block and instantiates the module. A worked
example of that call, `terraform/examples/preview/`, lives only in the
oss-skeleton repository (OSS-Ventures/oss-skeleton) and is never shipped.

## How a pull request gets a preview

1. A person applies the **`preview` label**. Bots and GitHub Apps do not count:
   the deploy reads the pull request's label events and refuses unless the last
   `preview` labelling was by a user and not through an App.
2. Only a pull request whose head is in this repository qualifies: a fork's is
   never built, and neither is Dependabot's.
3. Every later push to the pull request is built and deployed while the label
   stays. **Removing the label destroys nothing**: it stops new deploys (and
   aborts one that has not yet mutated anything), and the services and database
   stay until the pull request closes.
4. Closing the pull request tears the preview down (§ Lifecycle).

The deploy leaves one comment on the pull request, replaced on every run, that
holds the service URLs and the database branch name, or says why nothing was
deployed (label removed, no image for a service, soft cap reached, failure).

## The three workflows

| Workflow | Trust | Runs on | Holds |
| -------- | ----- | ------- | ----- |
| `preview-build.yml` | **untrusted** — runs the pull request's own code | `pull_request` (opened, synchronize, reopened, labeled) | `contents: read` and nothing else: no `id-token`, no environment, no secret |
| `preview-deploy.yml` | trusted — the default branch's file | `workflow_run` of the build, when it succeeded | the cloud identity, the Neon key, `pull-requests: write` |
| `preview-lifecycle.yml` | trusted — the default branch's file | `pull_request_target` closed, a nightly schedule, `workflow_dispatch` | the cloud identity, the Neon key |

**Hand-off.** The build builds one OCI archive per service
(`docker buildx build --output type=oci`, no daemon-side load, no cache) and
uploads each as an artifact `preview-image-<service>`, plus `preview-meta`
(pull request number, head SHA), all kept one day. Nothing else crosses over:
the deploy treats every artifact as data (§ Trust). A build for a service the
pull request adds is made but not deployed until the default branch lists it; a
build that lacks an image for a service the default branch lists makes the
deploy comment "rebase on the default branch" and stop.

**The per-PR lock `preview-<n>`.** The deploy job and each teardown job take the
same concurrency group, `preview-<n>`, with `queue: max` and never
`cancel-in-progress`. A cancelled deploy can leave a branch or a service half
made, and a cancelled teardown leaves resources behind, so a later run waits its
turn instead of killing the one in flight; each run then re-reads the pull
request's state from the API once it holds the lock, so a run that lost the race
acts on what is true now. The build's own group is `preview-build-<n>` and does
cancel: a newer push replaces an older build, and a cancelled build holds
nothing. The group is set on the job, not the workflow, because a
workflow-level group is taken before a job's `if:` is read, so an unrelated
`labeled` event would cancel a running build and then skip itself.

## What a preview holds

| Resource | Name | Made by |
| -------- | ---- | ------- |
| Cloud Run service | `<service>-pr-<n>`, labelled `managed-by=oss-skeleton-preview` and `preview-pr=<n>`; min instances 0 | the deploy |
| Neon branch | `preview/<repository_id>/pr-<n>`, a child of the hand-prepared base branch `preview.neon.base_branch` | the deploy |
| Image | `<region>-docker.pkg.dev/<project>/<repository>/<service>:pr-<n>-<sha8>`, in the `preview` Artifact Registry repository, deployed by digest | the deploy; expired by the repository's cleanup policy, never deleted by a workflow |

The Neon branch name carries the numeric repository id, so two repositories that
share a Neon project never list or delete each other's branches. A service
`private` (the default) is invokable by the preview runtime service account
only; `public: true` allows unauthenticated calls.

## The database contract

- **The base branch is prepared by hand and versioned by name.** The project
  picks a Neon branch name (`neon.base_branch`; a new generation is a new name,
  such as `preview-base-2`), loads main's schema and the data `preview.data`
  names into it — **demo data only** under `demo`, the default, or a copy of
  staging data under `copy-staging` (§ Copy-staging data: an accepted risk) —
  and creates the marker table `_preview.ready` (a schema `_preview` with a
  table `ready` holding one row). The deploy refuses a branch whose marker it
  cannot read, and deletes the branch it just made, so no later run meets a
  half-prepared one. The marker says the base is prepared, never which kind of
  data it holds. Nothing refreshes the base: a project that wants fresh data
  prepares a new base and changes the name.
- **Every branch gets its own password.** The deploy resets the role's password
  on each branch it creates or reuses, waits for the operations Neon returns,
  and only then reads the connection URIs (masked in the log). A branch never
  keeps the base's password.
- **A service with `database: true` receives the branch's owner URL** in
  `database_url_env` (default `DATABASE_URL`, pooled) and, when set,
  `direct_url_env` (direct). The pull request's migrations run in that service
  **at start**, not in a job: the build has no credential and the trusted
  workflows never run pull request code. The migrator must therefore be
  **idempotent and run under a database advisory lock**. `max_instances` limits
  the count of instances but is not a guarantee that one starts alone, so do not
  rely on it for that.
- Every service also receives `PREVIEW_PR=<n>`, which a project may use to
  recognise a preview.
- A soft cap, `max_concurrent` (default 5), stops a pull request that has no
  branch yet from creating one once that many others exist. It is advisory: two
  deploys for different pull requests are not serialised against each other.

## The `preview` block

`.skeleton/project.json` may carry one optional `preview` object, read by the
workflows from the **default branch's** copy and validated at `make
skeleton-render` and `make harness` by `.skeleton/render_preview.py`; an unknown
key is refused at every level. The deploy re-validates the same fields in `jq`
before using them.

| Key | Required | Meaning |
| --- | -------- | ------- |
| `neon.project_id` | yes | Neon project, `[a-z0-9-]{1,60}` |
| `neon.base_branch` | yes | The prepared base branch (§ The database contract); never starts with `preview/` or `-` |
| `neon.database`, `neon.role` | yes | SQL names; the role whose password is reset per branch |
| `neon.database_url_env`, `neon.direct_url_env` | no | Env names for the pooled and direct URI; default `DATABASE_URL` and none; the two differ |
| `env` | yes (may be `{}`) | Literal env for every service; public repo data, so a secret-looking name (`SECRET`, `PASS`, `TOKEN`, `API_KEY`, ...) is refused: use `secrets` |
| `max_concurrent` | no | Soft cap, 1 to 20, default 5 |
| `data` | no | What the base branch is declared to hold: `demo` (the default when absent) or `copy-staging`. Any other value is refused by the renderer and by the deploy; the lifecycle reads no mode, so no value stops a teardown. Under `copy-staging` a service with `public: true` is refused — hygiene, not protection (§ Copy-staging data: an accepted risk). The deploy's comment names the configured mode, not what a reused branch holds (fact 5) |
| `services` | yes | One to eight services (below) |

A service:

| Key | Required | Meaning |
| --- | -------- | ------- |
| `name` | yes | Lowercase words joined by `-`, at most 30 characters, no `pr` segment, unique; the Cloud Run service is `<name>-pr-<n>` |
| `context`, `dockerfile`, `target` | `context` yes | Docker build: repo-relative paths (`.` allowed for `context`), a build stage name |
| `port` | no | Container port, default 8080 |
| `public` | no | Unauthenticated access, default false |
| `database` | no | Receives the branch URLs, default false |
| `env`, `secrets` | no | Literal env; and `ENV_NAME: preview-<id>` Secret Manager ids, mounted at `latest`. A name set by two sources is refused |
| `url_env` | no | Exports this service's URL to services listed **after** it |
| `self_url_env` | no | Env names that receive the service's own URL |
| `url_build_args` | no | Build args whose value is the URL of a listed service, computed from the name, the pull request and the project number before that service exists |
| `max_instances` | no | 1 to 5, default 1 |
| `cpu`, `memory` | no | Default `"1"` and `512Mi`; memory must sit in the range for the cpu |

| cpu | memory, from to |
| --- | --------------- |
| `1` | 512Mi to 4Gi |
| `2` | 512Mi to 8Gi |
| `4` | 2Gi to 16Gi |
| `6` | 4Gi to 24Gi |
| `8` | 4Gi to 32Gi |

The cpu/memory table is written twice, as `CPU_MEMORY_MIB` in
`.skeleton/render_preview.py` and as `memok` in `preview-deploy.yml`;
`.github/scripts/preview-workflows.test.sh` holds the two equal, and a change
goes in both. An absent field is deployed as its default, so removing a field
resets an existing service to it. A service name plus `-pr-` plus the pull
request number must also fit the Cloud Run name budget, and the build refuses a
URL segment longer than 63 characters.

## Trust

### What holds, and the mechanism

- **The pull request's code never holds a credential.** The build has
  `contents: read` only. The Neon key is an environment secret of `preview`,
  whose deployment branch policy admits the default branch only, and the cloud
  identity is federated (next point), so a `pull_request` or `push` workflow on
  a feature ref reaches neither.
- **The trusted workflows run only default-branch code.** `workflow_run`,
  `pull_request_target`, `schedule` and `workflow_dispatch` all execute the
  workflow file from the default branch. Every checkout is the default branch's
  SHA, sparse to `.skeleton/project.json`; there is no `uses: ./`, no image is
  loaded or run, and no workspace path is executed.
- **Artifacts are data, normalised by the job before any authentication.** The
  deploy checks each artifact's API record (run id, head SHA, repository ids,
  not expired, digest, size, unique and expected names), downloads it, verifies
  the digest, and unpacks the zip itself with Python, rejecting absolute and
  `..` paths, links, special entries, duplicates and over-large or over-many
  entries. It then lays the image out as plain files in a fresh directory,
  proving the OCI layout holds one manifest and **no descriptor with a `urls`
  field** (skopeo would fetch a foreign layer from any URL one names). Only then
  does it authenticate, and skopeo only ever reads that laid-out directory:
  never the archive.
- **Cloud tokens are issued to two files on the default branch, and nothing
  else.** The workload identity provider's condition pins the repository id,
  the owner id, the `refs/heads/<default>` ref, and pairs each workflow file
  with its events: the deploy only under `workflow_run`, the lifecycle only
  under `pull_request_target`, `schedule` or `workflow_dispatch`. A pull
  request's workflow carries a `refs/pull/<n>/merge` ref and is refused.
  The pool is the module's own, so a project's existing pool grants nothing.
- **No injection through payload fields.** No `${{ }}` appears in any `run:`
  block; inputs reach the shell through `env:` as numbers and SHAs matched
  against a regex, and config values go from `jq` into single argv items.
- **The deploy re-reads the pull request** (open, same head SHA, same
  repository, labelled) after taking the lock and again before the first image
  push, the Neon branch, the Cloud Run deploy and the comment, so an unlabel or
  a newer push aborts a deploy that has not happened yet.
- **The runtime reads only `preview-*` secrets.** The runtime service account
  has `secretAccessor` on the containers the module creates from `secret_names`
  (names must start with `preview-`), and the deploy refuses any other id. The
  deployer may act as the runtime service account and no other.

### Limits

These are limits of the design, not bugs to be fixed by configuration.

- **A same-repository pull request author controls every byte of the images
  deployed for the services the default branch lists.** The build is not an
  attested builder, and an environment's protection authenticates the control
  plane, not the artifact.
- **That image runs with the preview runtime service account, its branch's
  database owner URL and every `preview-*` secret the account can read.** All
  preview secrets must therefore be **fake, interchangeable and free of side
  effects**; a real credential in a `preview-*` secret is handed to anyone who
  can open a same-repository pull request and get it labelled.
- **Whoever can push to the default branch is the trust root.** The workflows,
  the config and the identity condition all come from there.
- **A same-repository author can reach secrets that ordinary workflows can.**
  The repository must hold none worth stealing outside the `preview`
  environment.
- **The deployer's `roles/run.admin` is project-wide.** Cloud Run has no
  resource to scope service creation to; the optional `run_admin_name_condition`
  narrows it to `*-pr-<n>` names, and stays off until the canary shows the
  condition works.
- **A private service needs an ID token** to be called, from a browser or from
  another service: only the runtime service account holds `run.invoker`.
- **The soft cap is advisory** and the nightly sweeper is bounded
  (§ Lifecycle).

## Copy-staging data: an accepted risk

`preview.data: "copy-staging"` deploys previews on a base branch that holds a
copy of staging data. These are facts about that mode, and none of them is
mitigated by the skeleton:

1. **The pull request's code can read the data and send it anywhere.** The
   pull request author controls the deployed image (§ Limits), and a
   `database: true` service receives the branch's database owner URL. Cloud Run
   allows outbound traffic by default and keeps container logs. A private
   service and the `preview` label do not prevent this.
2. **Retention is not bounded.** The copy lives in the hand-prepared base
   branch, which nothing refreshes or expires. Neon keeps a deleted branch
   recoverable for a period. Logs and any copy the code exported outlive
   teardown. The nightly sweeper is eventual and has no maximum age.
3. **Nothing in the database proves which kind of data the base holds.** A
   marker there is writable by the pull request's own code. The mode is
   whatever `project.json` says.
4. **Access is not staging's.** Anyone who can open a same-repository pull
   request and get it labelled gets the data, through their own code; so does
   anyone who can read the preview project's Cloud Run logs, and anyone with
   access to the Neon project that holds the base branch. The list is not
   exhaustive.
5. **Switching back to `demo`, or disabling previews, cleans nothing up.**
   Branches that already hold copied data — the base and every preview branch
   made from it — are deleted by hand. Until then an open pull request's next
   deploy reuses its branch, still holding the copy: the config's current mode
   then decides the rest, so a switch to `demo` lets `public: true` expose that
   copy without authentication, and the pull request comment, which reports the
   configured mode and not what the branch holds, calls it demo data.

Two things the skeleton does under this mode are hygiene and nothing more:
render and deploy refuse a service with `public: true` while `preview.data` is
`copy-staging` (fact 5 says when that no longer holds), and teardown on close and the nightly sweeper
delete preview branches as they always do (§ Lifecycle). Neither protects the
data from the pull request's own code.

No guarantee is claimed. A project that opts in states its own acceptance in
`AGENTS.md` § Project: who accepted the risk, and when. The skeleton's own
acceptance is in the oss-skeleton decision history (OSS-Ventures/oss-skeleton,
entry 2026-10-19 "Previews on a copy of staging data"), which is never synced.

## Setup and first apply

In order. The workflows stay inert until the last step, so a half-set-up
project fails nothing.

1. **Neon.** One Neon project per repository is recommended; branch names carry
   the repository id, so sharing one does not collide. Prepare the base branch
   (§ The database contract): schema, demo data — or, under `copy-staging`
   only, a copy of staging data — and the `_preview.ready` marker. Name it the
   way you will version it.
2. **Apply the module with `enabled = false`**
   (the worked call is `terraform/examples/preview/main.tf` in OSS-Ventures/oss-skeleton, which is not shipped): the APIs, the
   `preview-github` workload identity pool and provider, the deployer and
   runtime service accounts, the `preview` Artifact Registry repository and its
   cleanup policies, the secret containers, the GitHub `preview` environment
   with its branch policy, and the `PREVIEW_*` repository variables. Apply
   through `.claude/bin/tf-apply` (`AGENTS.md` § Applying).
3. **Set the Neon key**, never in Terraform state:
   `gh secret set PREVIEW_NEON_API_KEY --env preview`. A project-scoped key
   keeps it from reaching other Neon projects.
4. **Create the secret values** for every name in `secret_names`, by hand, with
   fake values.
5. **Add the `preview` block** to `.skeleton/project.json` on the default branch
   and run `make skeleton-render`.
6. **Set `enabled = true` and apply.** That sets `PREVIEW_ENABLED`, which every
   job reads first.

Registry cleanup starts as a dry run (`registry_cleanup_dry_run = true`): read
the audit log, then turn it off. The policies expire `pr-` tags after 14 days by
default and untagged images after a day.

### Canary checks

Record each result in the project's infrastructure doc. They prove what the
module's condition and the workflows assume and cannot show offline:

- STS **accepts** the deploy workflow on the default branch under
  `workflow_run`, and the lifecycle workflow there under its three events.
- STS **rejects** a pull request's `pull_request` workflow, a
  `workflow_dispatch` of the lifecycle from a feature branch, and `gate.yml`.
- The attribute mapping's `split()` on `assertion.workflow_ref` works as the
  module's comment assumes.
- Optionally, with `run_admin_name_condition = true`: creating a service whose
  name does not match is refused, and a `*-pr-<n>` service is not.
- A pull request's Neon branch, created from the base, carries the
  `_preview.ready` marker, and the deploy refuses a base without it.
- `queue: max` behaves as GitHub documents (a pending run waits instead of
  replacing or cancelling), and a job skipped by its `if:` does not take its
  concurrency group.
- Neon's operations listing honours the limit the deploy requests, which is the
  documented maximum.

## Lifecycle

- **Teardown happens on close and only on close.** `pull_request_target` closed
  starts a teardown job for that number under the same `preview-<n>` lock. After
  taking it, the job re-reads the pull request: one that is open again (a
  reopen, or the sweeper racing one) keeps its preview and deletes nothing. The
  job attempts every deletion (each `<service>-pr-<n>` whose name and label
  agree, then the Neon branch, waiting until it is no longer listed), counts
  failures without stopping early, and fails once all were tried. It comments
  the outcome; a failure or a cancel says the nightly sweeper retries.
- **The nightly sweeper** (a schedule, and `workflow_dispatch` on the default
  branch only) lists the project's preview branches and the labelled Cloud Run
  services, keeps the numbers whose pull request is closed, and tears those down
  the same way: **at most 100 pull requests a night**, the rest waiting for the
  next. A number that is no pull request in this repository is skipped with a
  warning and its resources are left alone; any other lookup failure fails the
  run rather than deleting on a guess.
- **The Neon branch comment** says the branch is "no longer an active branch":
  Neon may keep a deleted branch recoverable for a period, and the workflow does
  not query that.
- **Images are not deleted by a workflow**: the registry's cleanup policy
  expires them.
- **A project that adds a service** the default branch lists, while an open
  pull request predates it, gets the rebase comment on that pull request's next
  deploy.

## The per-PR exception to Terraform

`AGENTS.md` § Infrastructure makes Terraform the owner of every resource and
asks that each exception be named. This is the skeleton's: **CI creates the
per-PR resources** (the Cloud Run services, the Neon branches, the image
tags), because their number and lifetime follow pull requests and a state file
per pull request would be the drift it avoids. **Terraform owns the shells**:
the service accounts, the workload identity pool and provider, the registry and
its policies, the secret containers, the GitHub environment and the
`PREVIEW_*` variables. A project that adopts previews lists the per-PR
resources as an unmanaged exception in its infrastructure doc, naming the
labels `managed-by=oss-skeleton-preview` and `preview-pr` that find them, and
never reconfigures one by hand: the next deploy resets it.
