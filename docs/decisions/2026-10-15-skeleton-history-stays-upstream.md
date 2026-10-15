# The skeleton's decision history stays in the skeleton

The skeleton's decision history used to be skeleton-owned and synced into every
project. A project's own ADRs share the conventional path, `docs/decisions/`, so
a sync collided with them, and the history it shipped described the skeleton, not
the project. The manifest now marks `docs/decisions.md` and `docs/decisions/` as
`skeleton-only`: tracked here, never shipped, never locked. A project that an
earlier sync had shipped them to loses an unchanged copy on its next sync, by
the rule for an owned file the skeleton dropped, and keeps one it edited. No
retirement-ledger entry was added: it would force `--retire` on every project
and leave the copies of a never-synced project red.
