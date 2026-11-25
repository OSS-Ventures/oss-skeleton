# The previews module is removed

The `previews` catalogue module (per-PR preview environments: three workflows,
a Terraform module, its render schema and its doc) was already marked deprecated, "it moves to
Maestro". Maestro now tracks taking it over (OSS-Ventures/oss-maestro#897), so
the skeleton stops shipping it. The reference code stays in git history at
2c26c7d. The two decisions that built it,
`2026-10-15-per-pr-previews.md` and `2026-10-19-preview-copy-staging.md`, stay
as history.

## What was deleted

- **The module**: `.github/workflows/preview-{build,deploy,lifecycle}.yml`,
  `terraform/modules/preview/`, `terraform/examples/preview/` and
  the previews doc.
- **Their suites**: `preview-{workflows,lifecycle,terraform}.test.sh` and
  `preview-harness.py`, with their `.skeleton/harness-suites.mk` lines.
- **The `preview` key of `project.json`**: `.skeleton/render_preview.py`, its
  loader and validate call in `.skeleton/render`, and the key's documentation.
- **The catalogue entry** (and the `terraform/modules/preview/` exclude of the
  terraform module's pre-fill, whose `meaning` was refreshed with no `rev`
  bump: what the module does did not change), the manifest lines, the README
  row, and the `Preview data` field of `AGENTS.md` § Project.
- **The only dependency edge**: `previews` required `terraform`. The catalogue
  now declares no `requires`; the field and its generic checks stay, tested on
  a synthetic catalogue.

## What a project still holding it meets

- **Its files**: the retirement-ledger group `previews` (not `module-`
  prefixed) lists every file the module shipped, each `owned`, since the ledger
  names files and never directories. A project still holding any is refused
  by the sync naming `--retire previews`, and `sync --check` fails while one is
  left.
- **A `previews` answer in `features`**: refused by name
  (`RETIRED_MODULES` in `render_features.py`, beside the unknown-module check),
  in English and in French, with what to delete and a pointer to Maestro
  #897 and this file. An unknown slug keeps its own message.
- **A `preview` block**: refused as a retired top-level key
  (`RETIRED_TOP_KEYS` in `.skeleton/render`), the way `docs_check` was.
- **Its `AGENTS.md` § Project field**: a project that copied the `Preview data`
  field with its `<!-- module:previews -->` tag keeps it as its own text; the
  tag no longer names a module and the field is the project's to delete.

- **Leftovers of an old template copy**: a lockless copy made before this
  removal may keep `terraform/examples/preview/` and the preview suites, which
  were skeleton-only and are no longer tracked; delete them by hand (the
  example's `main.tf` points at the module `--retire previews` removes).
- **A false Terraform signal before the sync**: until `--retire previews`
  deletes the module's `.tf` files, the pre-fill of `terraform` reads them as the
  project's own and says so on its card; the answer is the same (on) and the
  files go with the retirement, so the exclude is not kept. The project's
  `AGENTS.md` `Preview data` field is likewise its own to delete.

**Scope of the refusals.** A `features` block holds one answer per catalogue
module, so every project that answered the catalogue while `previews` was in it
holds `previews: {"on": false, ...}` even if it never used the module; every
synced project also holds the module's non-active files. Each therefore meets
both refusals once, on its next sync, and needs one hand edit of `project.json`
plus `--retire previews`. An `off` answer was considered inert and rejected: it
would add a special case to the catalogue path for a one-time edit.

A project with a `features` block written without `previews`, and without the
files, syncs as before.
