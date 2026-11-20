# A delivery unit is sized in implement minutes, with ceilings and an Expected size line

The size floor of a delivery unit was "about 150 expected changed lines, tests
included". It was prose only, no check read it, it came without a decision
record, and there was no ceiling.

## Context

A project measured its own Maestro pull requests over 14 days and proposed a
change (issue #243). **These figures are the project's, second-hand, and not
verified here**: 33 pull requests, a median of 127 production lines, review,
referee and recap at about $2.4 of fixed cost per pull request against about
$1.5 to implement the median unit, and line count a poor predictor of implement
time (r=0.14) where the task kind predicts it. The numbers 45 (minutes, floor),
90 (minutes, ceiling per step), 1000 (production lines) and 400 (lines for a unit
on a `full-review` run row) are that project's. The skeleton ships them as
defaults a project overrides in the `delivery` block of `.skeleton/project.json`
(`docs/project-json.md` § Sizing a delivery unit).

## What was decided

1. **The floor is in estimated implement minutes**, about 45 by default. Under it
   is the warning `unit-below-floor`, never a refusal; the fix is to group, never
   to re-estimate. A shared seam and any issue with `## Reproduction` are exempt.
   Minutes by task kind are the project's (an optional § Project field,
   `Delivery sizing`).
2. **Ceilings per project**: 1000 production lines and 90 implement minutes per
   step, 400 lines for a unit that owns a path under `.github/`, `terraform/`,
   `.githooks/`, `.claude/hooks/` or a configured migration directory (the
   checked rows of `full-review`'s threshold; the planner applies 400 to a
   project's "Cannot get wrong" paths by judgement, unchecked). Over the
   per-step minutes the unit is an epic or two units; over a line ceiling it is
   two units, an epic's total being the unit's. Warnings, never refusals.
3. **An epic is also a grouping tool, in its narrow form**: only when the grouped
   standalone issue would exceed the per-step ceiling; otherwise one grouped
   standalone issue. Vertical slices of at least about 30 minutes, one pull
   request.
4. **Group by visible surface and by risk area**: `full-review` run-row tasks
   together, so the human review runs once; presentation-only tasks stay out.
5. **A Reproduction lot inside a grouping epic is allowed**: Maestro routes the
   implement step per lot, from the lot's own issue (read in its code by Maestro
   Main, not run end to end). A standalone issue with `## Reproduction` stays alone.
6. **Shared files**: units are not merged because they own the same file; merge
   only when two change the same function or contract, otherwise the seam ships first.
7. **An open `## Questions` is never folded into a ready unit**, and **every issue
   that describes a change (an epic, a lot, a standalone issue; a decision
   issue none) carries `Expected size: ~<N> implement minutes, ~<M> production lines`**
   outside the recap, production lines counted as `full-review` counts them, an
   epic's line the unit total and each lot's line its own size. `size-missing` is refused at the session audit only,
   `size-malformed` everywhere.
8. **Every epic keeps the human `full-review`**
   (`2026-10-28-bot-review-spares-the-human-full-review.md`).

## Rejected

- **An integrator path or one docs task per epic** to absorb shared files: it does
  nothing for standalone issues, and a trailing docs task breaks the rule that
  docs ride in the code's commit (`AGENTS.md` step 6).
- **Epics as a free grouping tool**, below the per-step ceiling: one grouped
  standalone issue already does it (`docs/lots.md` § Delivery units).

## Risks

- **Gamed estimates**: inflated past the floor, shrunk under a ceiling. The only
  fix a warning allows is grouping; comparing estimates with merged diffs and run
  minutes is the project's to do.
- **Bigger human reviews**, and less attention per line when risky changes share a
  diff; hence the lower ceiling for a unit on a run row.
- **Pressure to exempt grouping epics from the human review.** That is a trust
  change and needs the human's direct go.
- Mixed commits against "a commit is one logical change", and larger pull requests
  resyncing more often.
- **Maestro's routing of a Reproduction is per implement step; an epic-level
  gate-fix or fix step reads the epic body, which carries no Reproduction, so it
  uses the default model, not the pair.** Read in Maestro's code, not verified in
  a real run.

## Maestro

Nothing here changes Maestro: it reads headings, not free lines, and routes a
Reproduction per implement step as it already does.
