# make doctor fails while a project has no lock

A copy of the template that was never synced has no `.skeleton/lock`, and
nothing failed: it could stay lockless for months.

## What was decided

- **Doctor checks the lock.** Outside the skeleton itself, `make doctor` prints
  one `✗` line and fails when `.skeleton/lock` is missing, empty, a link, or
  holds no line `source <40 lowercase hex>`. The line names the first sync:
  `/skeleton-sync` (`docs/sync.md` § Importing into an existing project).
- **The skeleton is exempt**, read off its origin by `.github/scripts/is-skeleton`.
- **`make harness` is unchanged** and stays green from the first copy.
- **Doctor never judges the lock's content.** Whether it is current is
  `sync --check`'s question, inside `make harness`.

The owner's answer, verbatim, to the option "make doctor échoue tant que le
premier sync n'est pas fait, et affiche la commande. make harness reste vert. Le
squelette lui-même est exempté. Renverse en partie la décision enregistrée : je
l'écris dans l'historique.": « ✗ bloquant (Recommandé) ».

## What it partly reverses

The closed archive (`../decisions.md`) rejected "A missing lock treated as
drift" for `make harness`. That still holds for the harness; doctor now treats a
missing lock as a setup gap. The archive is never edited.

## Why

Without a lock nothing fails, and the checks that need it do not run:

- `owned-files` exits 3 outside the skeleton;
- `ruff-check`, `pipefail-pipes`, the suite-list check of `skeleton-mk.test.sh`
  and the x-bit check of `protected-branches.test.sh` print a `skip` line and
  pass, checking nothing.

## Rejected

- A `·` line: informational, so a lockless copy still passes.
- A bare `[ -f ]`, which passes an empty file or a link.
- Naming `make skeleton-update` in the line: a template copy's first sync needs
  module answers, which only `/skeleton-sync` or `--features-from` gives.

## Limits

- A fork of the skeleton under another origin gets the `✗`, by `is-skeleton`'s
  design; the same fork already skips `ruff-check` and `pipefail-pipes` as a
  project would (`docs/sync.md` § The lock and `--check`).
- Only a copy made from the template after this merges meets the line before its
  first sync: a project receives this `skeleton.mk` through a sync, and that
  sync writes the lock in the same run.
- `make catalogue-profiles` syncs and commits before it runs doctor, so its
  profiles keep passing.

Rollback: revert the pull request.
