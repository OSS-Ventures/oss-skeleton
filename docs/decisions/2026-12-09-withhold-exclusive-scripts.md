# An off module no longer ships its exclusive scripts

A project that turned a module off still received that module's scripts, because
the sync withholds only the catalogue's `active` paths. The human's words: "J'aimerais
juste pas trop sync de fichiers", "surtout des fichiers non necessaires".

## What changed

- `agents-eval` lists its launcher, every file of its package and every scenario
  under `.skeleton/eval/` as active, by exact path; `lots` lists `.claude/bin/lot`;
  `terraform` lists `.claude/bin/tf-apply`. Off, the sync copies none of them.
- Their meaning hashes are refreshed; no `rev` is bumped. The answer still expresses
  the same choice, and `--retire` separately obtains consent to delete files.
- The scratch-tree suite for `lots` asserts the launcher is absent instead of running
  its sibling suite, which runs with the module on. The `plan-challenge` scenario
  points at `.claude/bin/docs-check`, which every project ships.

## What stays shipped, on purpose

- `docs/agents-eval.md`, `docs/lots.md`, `docs/terraform.md`: other docs cite them
  and `docs-check` fails on a missing target.
- Both hooks of `guards` and the `codex` pair (`codex-run`, `plan-challenge-gate.sh`):
  `settings-merge` removes a hook registration only when it is a clean copy, so a
  project that edited one would keep a registration pointing at a deleted hook.
- Shared helpers that always-on code loads.

## What a project meets

A locked project holding one of these files for an off module is refused once by the
next sync until `--retire module-<slug>`; one that edited a file is refused outright.
Two empty directories can remain after `--retire`, `.claude/bin/agents_eval/` and
`.skeleton/eval/`; git ignores them, so they are harmless.

## Follow-up

The sync's own messages (in `.skeleton/sync`) still describe an off module's files
as "scripts and docs nothing loads". That wording is no longer exact for the three
modules above and is left for a follow-up change.

## Not decided here

Withholding the docs of off modules and the shared files of other modules needs
`docs-check` and its callers to become module-aware: a separate design.
