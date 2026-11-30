# Previews on a copy of staging data: an accepted risk

A project (downstream-project) runs its per-PR previews on a copy of staging data, and
asked for the skeleton to support it. The skeleton default was, and stays,
demo data only.

## What was decided

On 2026-10-19 the owner accepted the risk for that project: `.skeleton/project.json`
`preview.data` may be `copy-staging`, with no protection claimed. The skeleton
keeps two pieces of hygiene (no public service while the mode is set; teardown
and the nightly sweeper as before) and states the risk as facts in
the previews doc (removed 2026-11-25; git history at 44137a3), section "Copy-staging data: an accepted risk".

## What was rejected, and why

A design that enforced "access and retention no wider than staging's" (a data
marker in the base, a maximum preview age, a labeller-permission check, public
services refused, which survives only as hygiene) was challenged by Codex and could not hold: the pull
request's author controls the image that receives the database owner URL, and
Cloud Run allows egress and keeps logs by default, so the data can leave the
moment a preview boots; the base branch never expires, so a per-branch age
bounds nothing; a marker in the database is writable by the code it polices;
the nightly sweeper is eventual. The alternatives offered were a sanitised
staging-derived base (recommended) and a project-specific protected lane; the
owner chose to accept the risk and document it.
