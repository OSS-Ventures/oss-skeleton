# Per-PR previews: static trusted workflows, one lock, artifacts opened in-job

Date: 2026-10-15. Reference: the previews doc (removed 2026-11-25; git history at 2c26c7d).

**Static, owned workflows instead of rendering.** The preview workflows are
skeleton-owned files, not output of `.skeleton/project.json`. A rendered
workflow would put project text into a file that holds the cloud identity; a
static one reads the project's block only as validated data, from the default
branch, through `jq`. The block is validated by `.skeleton/render_preview.py`
and never rendered. The price is that a project cannot edit the workflows, which
is the intent.

**One lock per pull request, queued, never cancelled.** Deploy and teardown for
a number share the group `preview-<n>` with `queue: max`. A cancelled deploy can
leave a half-made branch or service and a cancelled teardown leaves resources, so
runs wait and each re-reads the pull request after taking the lock. Only the
untrusted build cancels (its own group): a cancelled build holds nothing.

**Artifacts are normalised by the job, before any authentication.** The first
design handed the build's image archive to a tool in the trusted job. Review
found that an archive's symlink entries made that tool write outside the
directory it was given, over a script the job's later steps ran, and that a descriptor with a `urls` field makes skopeo
fetch a layer from an arbitrary URL. The deploy now validates each artifact's
provenance and digest, unpacks the zip itself, lays the OCI image out as plain
files, refuses foreign-layer URLs, and gives skopeo only that directory, all
before the cloud credential exists.

**Migrations run at start, in the service.** The unprivileged build has no
database to migrate and no per-PR secret channel; a trusted job running the
image would execute pull request code with the deployer's credentials; a Cloud
Run job was ruled out. The pull request's container migrates with only its own
branch's URL, so the contract is idempotent migrations under an advisory lock:
`max_instances` is not a once-guarantee.

**The repository id is in every Neon branch name.** `preview/<repository_id>/pr-<n>`
lets one Neon project serve several repositories, and lets the sweeper treat
any name that does not carry this repository's id as not its own.

**The base branch is prepared by hand and versioned by name**, with no nightly
refresh in this release: a refresh would add a race and a state machine for a
benefit a new base name already gives.

**Previews are off until enabled.** `PREVIEW_ENABLED` is set by the module's
`enabled` variable, last, after the Neon key and the `preview` block exist; every
job reads it first, so a project that has not set up previews fails nothing,
and one that half-set-up them does not fail every close.
