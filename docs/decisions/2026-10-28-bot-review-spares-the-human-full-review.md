# A bot's cross-family review can stand in for the human full-review on a row

A human-driven `full-review` (Claude and Codex) before merging a bot pull request
on a threshold row repeated what the bot's own pre-publish review already does
when that review runs a second model family. The rule named one bot and did not
say when its review counts.

## What was decided

- `AGENTS.md` § Before a bot pull request merges no longer names the bot: the
  bot's own review does not count, except as § Project's `Full-review doors` says.
- The field gains one clause, `bot review: cross-family`. A project writes it when
  its bot's pre-publish review runs a second family beside the first and settles
  each finding against the code. A bot pull request on a threshold row then needs
  no human-driven `full-review`.
- **An epic's assembled diff always gets the human review.** Nothing confirms the
  bot reviews the assembly rather than each pull request.
- **A run that reports a single-family review gets the human review** whatever the
  field says.
- **The skeleton does not read the bot's configuration.** The claim is the
  project's, and a bot's status line or key is the bot's to change, so neither
  side depends on the other's internals. The default stays the human review.

- **Known risk, accepted:** the single-family exclusion fires only when the run
  reports it. A bot that loses its second family without saying so still has its
  row's pull request spared. Requiring a success line was rejected (below), so
  silence fails open; the default, no clause, stays the human review.
- The archive entry in `docs/decisions.md` (size rows still run the review on a
  bot's change) is now conditional on this clause.

## Rejected

- A new § Project field: the existing one already narrows this review's doors.
- Checking the bot's configuration file in `maestro-config-check`: it would tie
  the skeleton's rule to one bot's schema.
- Waiting for the bot to print a success line: the rule would then rest on a
  feature nobody had asked for.
