# The Maestro onboarding doc is removed

The repository goes public, and docs/maestro.md mixed what a project must know
to fill in its `.maestro.yml` with the internal infrastructure of Maestro. The
human's decision was to delete it ("ca parait trop important, du coup on
delete"), keeping the module, `.maestro.yml` and `maestro:go`, described as a
compatible external build service, with no private links or issue numbers.

## What moved

`docs/agent-loop.md` gains `## Working with Maestro`, right after `## Epic mode`,
with four headings:

- `### What the project owner sets`: the keys the project fills, `make doctor`,
  the loader check, the `maestro:go` label, the statuses permission of the
  tags-only mode, and what the first runs taught;
- `### What Maestro refuses, drafts and waits on`: the whole list, the
  cancel-and-relaunch steps and the finished-run bullet included;
- `### No file holds`: the subsection and its rollback table;
- `### Skipping CI on what Maestro's gate already passed`: the subsection,
  changed only in its pointers and in naming no App.

The framing sentence is in that doc's intro and in the README: Maestro is OSS
Ventures' internal build service, and the skeleton reaches it as a compatible
external build service.

## What was dropped

By heading and purpose only: the title and intro, the once-only setup of the
shared infrastructure, onboarding steps 2 to 6, the loader command run from
Maestro's checkout, the machine-quota bullet, and the metrics names.

## Retirement

The file leaves the manifest and the `maestro` module's file list, and enters
`.skeleton/retired` as group `maestro-doc`. Each synced project passes
`--retire maestro-doc` once; an unchanged copy is deleted, an edited one is
kept and reported. A project whose own files cite the deleted doc fails
docs-check after its sync and rewrites those pointers.

## One-time edits of earlier decisions

Three earlier decision files were touched once: two pointers into the deleted
doc were retargeted to `docs/agent-loop.md` (the CI-skip decision and the wire
seams decision), and one private issue reference was removed (the previews
removal). A pointer into a deleted file fails docs-check, and a private
reference cannot go public.

## Rejected

- A stub doc kept between two standalone units.
- One standalone unit, over the 90-minute ceiling.
- Folding the removal into the specify and routing change.
