# Maestro merges its pull request when the human gave both labels

The skeleton's rules said Maestro never merges, and that a bot pull request
always gets a human review before a human merges it. The owner wants to give
`maestro:go` and `maestro:merge` together so the pull request lands on `main`
with no human review.

## What was decided

The owner's words, verbatim, with the project's name cut: « […] j'aimerais quand
meme pouvoir utiliser maestro:merge (comme ca je peux mettre maestro:go et
maestro:merge en meme temps), du coup ca mergera directement sur main ». Asked
to settle it, the owner answered « ok reco » to this recommendation: "Oui, pour
tout: with both labels Maestro merges without a human review; you re-read what
accumulated on main before tagging if you want".

- **The rule**: with `maestro:go` and `maestro:merge` both given by the human,
  Maestro may merge its pull request to `main` with no human review, for every
  change. Without both, nothing changes. `AGENTS.md` § Autonomous agent and
  § Before a bot pull request merges carry it, and their mirrors follow.
- **It supersedes** "Maestro never merges" and, for pull requests carrying both
  labels, 2026-10-28's "An epic's assembled diff always gets the human review" and "A run
  that reports a single-family review gets the human review whatever the field
  says"
  (2026-10-28-bot-review-spares-the-human-full-review). That file is not edited.
- **What still guards the merge**, as Maestro's session reported it and not
  verified here: a human's approval of the head for a change to a
  `merge.human_paths` entry, never a pull request touching `.github/workflows`,
  the head equal to the gated head, and a re-gate when `main` moved.
- **The net**: the release tag's full run.
- **Untouched**: an agent of a session never merges a pull request without the
  human's explicit word, and no agent applies either label without the human's
  explicit word for that issue. A human merging by hand is unchanged.

## Rejected

- Review only for risky changes: `merge.human_paths` already covers them.
- Review always: then `maestro:merge` could not be given up front.

## Known limit

Maestro's contract, as this repository holds it (`.skeleton/maestro/schema.json`,
`merge.ready`), says the default `now` marks a clean run's pull request ready at
once, and that only `on_consent` keeps it a draft until `maestro:merge`. So in a
project whose queue runs with the default, the queue lands a pull request with no
`maestro:merge`, and the "only on `maestro:merge`" of `AGENTS.md` § Autonomous
agent does not hold there. The docs say a project in queue mode sets
`on_consent`; nothing checks it.

Closed: `.github/scripts/maestro-config-check` now refuses `merge.mode: queue`
unless `merge.ready` is `on_consent`, so the limit above no longer holds in a
project that passes the check.

## Rollback

Revert the pull request that carries this decision.
