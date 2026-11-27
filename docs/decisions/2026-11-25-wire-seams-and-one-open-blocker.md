# A wire contract is a seam, not an edge, and a unit keeps one open blocker

`/specify` drew chains of issues blocked by one another four and five levels
deep. Three rules shorten them, as text and its pins only: no audit code and no
depth budget.

## Context

About half of the edges on the four deepest chains of one studied project were
wire shapes, same-file order or non-seam mentions, so not real dependencies. The
study is not reproduced here; it names no project and no customer, and its
figures are not verified here.

The older rule (`2026-10-30-delivery-unit-sizing.md`, decision 6) says units are
not merged because they own the same file, and merges two only when they change
the same function or contract, otherwise the seam ships first; `docs/lots.md`
words it as a shared seam always shipping first, as an issue the units that read
it are blocked by. For a wire contract that rule made the consumer wait for a
producer it only meets across a language or process boundary.

## What was decided

1. **A wire contract is a `serves:` seam, never an edge.** A consumer that
   reaches the producer's output only across a language or process boundary
   declares ``serves: `<field or route>` from #<n> — <shape>; sample `<literal>` ``
   under `### Seams`, lists none of the producer's files under `### Reads` and
   has no `### Blocked by` entry for it, only when either merge order leaves the
   product usable. Both issues pin the same literal sample in `## Tests to land`,
   and the consumer adds a case where the field is absent. This supersedes
   decision 6 of the earlier file, for a wire contract only; that file is not
   edited.
2. **Order on one file is no edge.** Two issues that write one file meet in the
   resync (`docs/agent-loop.md` § No file holds). A sentence that only orders two
   writers is deleted, a `needs:` seam that only says where the dependant's own
   line goes is dropped with its Blocked-by entry, and a line that registers one
   thing in the shared file has one owning issue.
3. **An issue keeps at most one open blocker that is not an ancestor of another.**
   A second is cut by a `serves:` seam or ordered on a real seam between the
   two, and when neither applies the plan keeps both and says why.
   `### Blocked by` stays complete.

## Rejected

- **A depth budget, warning or refusal**: the human refused one.
- **Audit code for `serves:`**: the line is left unparsed by spec-audit; the
  plan auditor is the one check.
- **Dropping `### Blocked by` entries an ancestor already orders**: a real seam
  proves the entry, so it stays.

## Risks

- **No gate catches a contract the two sides read differently**: each side's
  tests pass on its own fixture. The same literal sample pinned in both is the
  only automatic guard, and it cannot catch a differing unit, so the sample
  carries the unit or the scale.
- **The cost of resyncs when two issues write one file is unmeasured**; the
  rollback criteria are in `docs/agent-loop.md` § No file holds, and rolling back
  is the human's call.
- **A producer closed unmerged** leaves its consumer on the absent state.

## Maestro

Nothing here changes Maestro: it reads `### Blocked by` as before and never reads
a `serves:` line.
