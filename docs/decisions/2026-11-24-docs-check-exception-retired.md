# The signed docs_check exception is retired

`.skeleton/project.json` could carry a `docs_check` block, a signed exception
raising `ROOT_MAX` and `OUTSIDE_MAX` of `docs-check` (never `BLOCK_MAX`). No
project uses it: the skeleton's own config and seed hold none, and the two
downstream projects that answered hold none. It cost about 190 lines of
`render_docs.py`, branches in `docs-check`, the sync and `skeleton.mk`, and
roughly 300 test lines. Issue 389 asked to replace it with ceilings that follow
Codex's `project_doc_max_bytes`; an independent challenge showed the replacement
is new complexity and reverses the 2026-10-20 decision that raising a ceiling
is never the fix. So the exception goes as a pure deletion.

## What was deleted

- **The derogation machinery of `.skeleton/render_docs.py`**: the block's
  validator, its expiry and the `DOCS_CHECK_TODAY` / `DOCS_CHECK_TESTING` clock,
  `--limits` and `--notice`, and its loading of the renderer.
- **The branches that read it**: `docs-check`'s derogation block and its
  derogated tails, `say_budgets` and `codex_cap_of` in `.skeleton/sync`, and
  `DOCTOR_DOCS_CEILINGS` in `skeleton.mk`.
- **Their tests and the `docs_check` rule cases**, and the docs that described
  the block.

## What is refused

A schema v3 `project.json` still holding a `docs_check` key is refused by
`.skeleton/render` as a retired top-level key (`RETIRED_TOP_KEYS`, beside
`RETIRED_PROFILES`), with the hand edit and no figure: delete the block, nothing
else changes. One check, so `render validate`, the sync (nothing written, no
lock) and its `--preview`, and `make doctor` (a `✗` line) say the same words. It
runs after `_check_version`, so a v2 file holding the block gets the version
message, and it needs no `render_docs`.

## What was kept

- **The ceilings**: `ROOT_MAX` 32768, `BLOCK_MAX` 22000 and `OUTSIDE_MAX`
  `ROOT_MAX - BLOCK_MAX` (10768), as the 2026-11-23 entry left them, with
  `render_docs.py --defaults` their owner for the sync.
- **The Codex cap reading** (`--codex-cap`, `--codex-fallbacks`): `docs-check`'s
  routing-table check and `instruction-sizes.py`'s chain check still measure
  against `project_doc_max_bytes`.

## What it costs

The escape hatch is gone. A project whose § Project outgrows 10768 bytes moves
detail into a project doc; raising a ceiling now needs its own ticket in the
skeleton. A project still holding the block gets a refused sync with a one-step
hand edit, never a broken tree.
