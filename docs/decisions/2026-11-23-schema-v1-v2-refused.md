# A v1 or v2 project.json is refused, not migrated

`.skeleton/render` rewrote a schema v1 or v2 `project.json` to v3, and the sync
staged that rewrite as a generated write with a report. Schema v3 dates from
2026-10-16, no known project still holds an older file, and the migration cost
upkeep on every new top-level block: each had to be appended to a list of keys a
v1 or v2 file predates (`V3_TOP_KEYS`), so the migration would never invent one.

## What was decided

- **A v1 or v2 file is refused everywhere it is read**, before any write, by one
  check (`_check_version`). The message is the hand edit: v2 sets `version` to 3
  and nothing else changes; v1 first deletes `command_permissions` and the
  profiles `implementer`, `opencode` and `referee`, then sets `version` to 3. Any
  other value keeps "`version` must be the integer 3".
- **The migration code goes**: the v1 and v2 paths of `migrate_config`, the
  retired-lane key lists, `V3_TOP_KEYS` (in the renderer and in the gate
  module), the sync's staged rewrite and its report, and the migrate fixtures.
  `render migrate` stays as the sync's v3 validator and returns a v3 file byte
  for byte.
- **`make doctor` prints the refusal** as a `✗` line, in the renderer's own words,
  and fails.
- **The refusal names no skeleton commit.** Hopping through a pinned commit does
  what the hand edit does in one or two steps, but needs a hard-coded sha
  mirrored in the renderer, the docs and the tests, runs through a sync that
  never receives later fixes, and fails in a shallow clone.

## What was kept

- **The sync's branch for a skeleton with no module catalogue.** It is dead for
  a real skeleton commit, but every base sync fixture runs through it;
  retiring it is a separate ticket if ever.
- **`render migrate` and `RETIRED_PROFILES`**: the first is the sync's v3
  validator, the second refuses a hand-edited retired profile by name.

## What it costs

A project still on v1 or v2 gets a refusal with a one- or two-step hand edit
instead of a rewrite, and loses nothing it would not have lost before.
