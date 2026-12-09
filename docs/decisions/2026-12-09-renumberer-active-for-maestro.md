# The migration renumberer is an active file of maestro

`.github/agent-migration-renumber` is run only by Maestro's external publisher, through the
`publish_checks` entry of its seeded configuration. Nothing in this repository loads it:
`maestro-config-check` compares command strings and never runs it, and `spec-check`,
`spec-audit` and `agent-issue-brief` do not reference it. It still shipped to every
project, with the module on or off. Same mechanism as
[withholding exclusive scripts](2026-12-09-withhold-exclusive-scripts.md).

## What changed

- `maestro.active` lists `.github/agent-migration-renumber` by exact path. With the
  module off, the sync does not copy it.
- The meaning hash is refreshed; no `rev` is bumped. The answer expresses the same
  choice, and `--retire` separately obtains consent to delete files.

## What stays shipped, on purpose

- `.github/agent-write-boundary`: `specify` depends on it (path folding in
  `agent-issue-brief`, used by `spec-audit`), so it must ship with maestro off. A test
  pins that a tree with `specify` on and `maestro` off still passes `spec-audit`.
- `.github/agent-migration-check`: left as it was; it is not part of this change.

## What a project meets

A locked project that holds the renumberer while maestro is off is refused once by the
next sync until `--retire module-maestro`; one that edited the file is refused outright.
A project whose separately held publish configuration references the command must
reconcile that before retiring, or its publisher will call a file that is gone.
