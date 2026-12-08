# The Maestro config is held, not shipped

A project's Maestro config is held by Maestro; the skeleton stops seeding
`.maestro.yml` into projects. The human's words: "on garde le template car il est
nécessaire dans l'app" and "Il n'y aura plus de fichier .maestro.yml dans les
projets".

## What changed

- `.maestro.yml` and its mirror `.skeleton/seeded/maestro.yml` are `skeleton-only`
  in `.skeleton/manifest`: tracked here as the template the schema checks read,
  never shipped, never locked. Their headers say so and the two stay byte-equal.
  No retirement-ledger entry: the ledger covers a path dropped from the
  manifest, not a skeleton-only one.
- The catalogue's `maestro` module no longer lists `.maestro.yml`, and the
  `maestro-filled` pre-fill signal is gone from `specify` and `maestro`; their
  pre-fill falls back to the catalogue default. The handler stays in
  `render_features.py` and `features`, so a historical catalogue holding the
  signal still validates and pre-fills.
- The tools already treat a commit with no `.maestro.yml` as held by Maestro.

## What the sync really does to a project

For a copy no lock records (every project's, since the file was seeded), the
skeleton-only preflight removes a tracked copy whose bytes match any version the skeleton ever shipped at that path: an
unfilled template, inert. An edited or filled copy is kept, and a `kept` line is
printed on every sync until the project deletes it. The old owned mirror
`.skeleton/seeded/maestro.yml` is removed from projects too, which is intended,
only when unchanged since the last sync: an edited mirror is kept by the lock
walk's "edited here" list.
`.skeleton/sync-paths.test.sh` pins the untouched copy, the edited copy and the
absent file, each through preview, sync and `--check`, and the same switch on a
locked project (synced while the file was seeded): an untouched copy and the old
mirror are removed, an edited copy is kept with its `kept` line, `--check` green.

## What a project does next

Each project deletes its own copy in its own pull request after its sync,
following the checklist in `docs/agent-loop.md` § The held config and deleting a
project's own `.maestro.yml`: the held version active and validated, no unpinned
live run or open pull request, and the project's own readers of the file fixed.

## Not in this change

Maestro refusing an epic with the epic block disabled that hides human lots,
trust in the direct merge status in the tags-only mode, and whether the CI gate
covers what Maestro's gate ran are filed separately.
