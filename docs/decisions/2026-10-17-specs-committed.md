# Specs: committed, beside the plan that is not

`AGENTS.md` used to say "neither plans nor specs are ever committed". The reason
held for the plan: it says how the code will be built, and it is wrong as soon
as the code diverges, with nothing to notice. But it also meant the spec had no
record of its own. Under `/specify` the decision ledger reaches the epic body,
inside the plan, where `issue-edit` keeps rewriting it; the human's own words
reach no issue at all. Outside `/specify`, nothing records either.

## What replaced it

The plan stays out of the tree, in the issue body. The spec — what was asked,
what was decided and why, what was refused or deferred, what is open — is one
committed file, `<specs dir>/<YYYY-MM-DD>-<slug>.md`, and the issue's first
comment links to it. It records what was decided on a date, not how the code
works. Once merged it is never edited: a change is a new file that supersedes
it, and a new comment linking that.

A project turns it off with the Specs field in `AGENTS.md` § Project, or names
another directory. Left as the placeholder or absent — the usual state of a
synced project, since a sync never writes § Project — it is on.

- **`specs/` at the root, not under `docs/`.** docs-check reads every
  `docs/*/*.md` against the current tree, so a spec quoting a file the feature
  has yet to create would fail the gate in its own PR, and an old spec would fail
  it the day a doc it named was deleted. A spec links only by URL pinned to a
  commit, which the relative-link check ignores.
- **Under `/specify`, published at step 10**, after the as-filed audit and the
  repair loop, so it records the decisions those can still change; in a PR of
  its own, since no lot reads it.
- **Committed by the agent working with the human, never by a Maestro run**,
  whose write boundary may not grant the directory and which was not in the
  conversation the spec records.

## What was rejected

- **The plan as the first comment.** It already has a place, the body, and the
  lots under `/specify`; a second copy is a second place to keep true.
- **The spec copied into the first comment.** Two copies of one text drift.
- **Editing the spec file in place.** A spec kept current turns into a
  description of the code, which is the plan's failure mode again.
- **The first comment posted at issue creation**, before the spec PR exists:
  it could not carry the PR number, and a failed publication would leave a
  link to nothing.
