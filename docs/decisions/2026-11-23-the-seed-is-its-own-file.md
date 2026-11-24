# The seed of a project's config is its own file

`.skeleton/project.json` is seeded, and its seed was the skeleton's own file of
the same name: a first import copied it, and a template copy held it byte for
byte, which the first sync then read as the project's. The file configures the
skeleton itself, so a setting made for the skeleton reached every new project.
The tags-only mode planned for the skeleton's own file would have given each new
project a `release_tags` block, a `gate.yml` with no pull request trigger and a
`tag verdict` job, and the catalogue's pre-fill would have turned the
`release-tags` module on from that block alone.

## What was decided

- **The seed is `.skeleton/seeded/project.json`**, an owned file of its own
  (covered by `owned .skeleton/`, no manifest line added). It is today's
  content, and it never holds `release_tags`, `features` or `preview`: a project
  answers those for itself. A first import is seeded from it.
- **A never-synced template copy's file is replaced by the seed.** With no lock,
  a regular file (never a symlink) whose bytes are a version the skeleton
  shipped at that path, and that differs from the seed, is replaced through the
  generated-file path the config migration already uses: staged, symlink-checked,
  rolled back with the rest. Nothing is asked; the preview and the sync each
  print one line naming it. The recognition is the one that already tells a
  lockless copy's owned files from edits (`skeleton_bytes`, the synced commit
  and the history).
- **What is kept**: a file that matches no shipped version (the project's own;
  one line says so, and that a template copy checked out with CRLF line ends
  looks the same) and every file of a project with a lock.
- **A shallow skeleton checkout refuses** when it cannot match a lockless file
  that differs from the seed, before anything is written, naming the full clone:
  a sync that went on would write the lock, and the retry would no longer be a
  first sync. A file equal to the seed, and a locked project, are not refused.
- **A `json-key` pre-fill signal is suppressed only while there is no lock and the
  file is bytes the skeleton shipped** (`features` reads the skeleton checkout's
  history, as the sync's `skeleton_bytes` does; the sync hands it the checkout
  with `--skeleton-root`). Every module whose pre-fill has such a signal is
  affected the same way (`release-tags`: a `release_tags` block; `previews`: a
  `preview` block). The project's own lockless file keeps its signal; a stored
  answer keeps its meaning.
- **`--adopt-rendered` is refused while the seed replaces the file**: it adopts
  the project's own config, which a template copy's skeleton file is not. The
  preview reports a project's own file as a `note:` (the seed is not used),
  apart from `would write:`, since the answers or a migration still rewrite it.
- **One rule for a lock**: a regular file, not a link, with a `source <40 hex>`
  line, as `make doctor` and `.skeleton/features` read it. The sync's first-sync
  test uses it, so an empty or source-less file is no lock there either, and a
  link or special file at the lock's path is refused before it is read.

## What it amends

`2026-10-27-not-replaying-what-is-proven.md` keeps `skip_tested_tree` in the
seed, in shadow, and says the skeleton's own `project.json` is that seed. The
setting moved to `.skeleton/seeded/project.json`, the skeleton's own file is
no longer the seed, and the seed has since dropped the setting
(`2026-10-27-not-replaying-what-is-proven.md`, amended).

## Why

- A file read as the project's on the first sync must be one made for projects.
- Replacing beats keeping: a copy that keeps the skeleton's file runs the
  skeleton's rendered workflows, and with the module answered off the same sync
  would delete `ci-tag`, which that workflow calls.
- Recognising by shipped bytes keeps an edited file safe: only a file the
  skeleton itself shipped is replaced.

## Limits

- A template copy renders the skeleton's own workflows until its first sync, so
  it syncs first (`docs/sync.md` § Importing into an existing project).
- A lockless project holding the skeleton's own file (an exact or an earlier
  version) is not pre-filled on for `release-tags` or `previews`; the same
  project holding its own file is, as before. A skeleton root that is the
  project's own repository (a copy running its own script) cannot say what was
  shipped, so it keeps the signal: a block the project holds is never pre-filled
  off by a guess. The two checks mirror each other
  (bash `skeleton_bytes`, Python `shipped_bytes`) and move together.

Rollback: revert the pull request.
