# The skeleton's own test suites run upstream only

Every project received a copy of the skeleton's test suites and fixtures and ran
them in its `make harness`, in Docker off Linux. They test the skeleton's own
tools against what the skeleton ships and read no project file that
`.skeleton/sync --check` does not already cover, so running them in a project
proved nothing a project check does not, for a cost in files, minutes and a
Docker dependency.

## What was decided

On 23 November 2026 the owner accepted the six recommendations of the design
report (issue 402):

- **The suites are `skeleton-only`**: every `*.test.sh`, the render, Maestro and
  extractor fixtures, `.skeleton/sync-cases`, `sync.test.lib.sh`,
  `sync-parts.sh`, `preview-harness.py`, `catalogue-profiles` and
  `.skeleton/harness-suites.mk`. `.skeleton/eval/` and
  `terraform/modules/preview/tests/` stay shipped.
- **`make harness` in a project is the project check**, `PROJECT_CHECK` in
  `skeleton.mk`, plus whatever the project appended to `HARNESS_SUITES`, now the
  documented hook for a project's own suites.
- **`harness-linux` needs Linux only when a suite is left to run**
  (`make -s harness-native-ok`).
- **Kept as they are**: `gate.route_harness`, `gate.harness_inputs`,
  `HARNESS_HANDED_OFF`, the `harness-route` record, every job name and
  `make harness` itself. Retiring the switches needs schema work for no gain
  while a project's own suites can still profit from them.
- **A template copy runs every suite until its first sync**, decided by the
  suites file being present, not by `is-skeleton`.
- **The `action pins` job drops its `verify-action-pins.test.sh` step.**
- **Each project sees one deletion diff** at its first sync on this version,
  with one summary line from the sync.
- **`make artifact-port-browser` and `make catalogue-profiles` say "skeleton
  only"** where their files are absent.

## Also fixed

- The sync's lock walk and skeleton-only preflight tested membership with a
  nested loop, quadratic in the lock; one awk per list replaces it.
- `docs-check` treats a documented self-test, a ledger mirror or an enforcement
  file that the manifest marks skeleton-only as absent by design where a lock
  exists.

## Why

A project's check is about as long as `sync --check`, runs without Docker, and
the skeleton still runs every suite itself before a change merges. Nothing a
project could break is left unchecked: what a suite proves about a project file
is proved by `sync --check`.
