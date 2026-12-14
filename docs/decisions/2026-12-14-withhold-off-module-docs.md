# An off module no longer ships a doc no on module needs, nor its index row

A project that turned Codex, the agents eval or the release tags off still received
the doc of that module, although no active module sends a reader into it. The
human's words, as for the scripts: "surtout des fichiers non necessaires".

## What changed

- `docs/codex.md`, `docs/agents-eval.md` and `docs/release-tags.md` join their
  module's `active` list. Off, the sync copies none of them.
- Their rows in `docs/instructions.md` carry the module's line tag, so the sync's
  composition of owned docs drops the row with the doc.
- `docs-check` check 2 skips a backticked doc path that is missing and that
  `features withheld` names, in a composed tree only: one call for all of them,
  and a failed call skips nothing.
- One bare pointer in `docs/agent-loop.md` becomes path-qualified (the comma
  removed), so it is skipped like the others when its doc is withheld.
- Their meaning hashes are refreshed; no `rev` is bumped, as for the scripts.

## The criterion

A doc joins `active` unless a shipped file that runs or loads with its module off
sends the reader into it. The three docs above are cited only by files that run
with their module on, by path-qualified pointers, which check 1 skips, or by
backticked mentions, which check 2 now skips.

## What stays shipped, and why

- `docs/lots.md` and `docs/agent-loop.md`: `/specify` reads them with `lots` and
  `maestro` off.
- `docs/terraform.md`: the GitHub path rule and the deploy-queues mirror cite it.
- `docs/secret-dump-guard.md`: cited by the always-on guard rules.

This supersedes the docs line of "What stays shipped" in the record of
2026-12-09 on withholding exclusive scripts, for the three docs named above.

## What a project meets

Release tags and the agents eval are off by default, so a locked project that
holds one of these docs is refused once by its next sync until it reruns with
`--retire module-release-tags` or `--retire module-agents-eval`. A project that
edited a copy is refused outright: the edit blocks turning the module off.
A path-qualified pointer into a withheld doc remains in a few shipped files;
a reader who follows one finds no file.
