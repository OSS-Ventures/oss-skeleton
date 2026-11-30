# History rewritten once, before the repository went public

The skeleton was made public in place, under the MIT licence of
`2026-11-27-open-source-mit.md`. Its history was rewritten once, on 2026-11-30,
so that nothing in it ties it to a client, a startup or a product of OSS
Ventures other than Maestro.

## What the pass did

- **Names.** Each name the human validated became the single token
  `downstream-project`, in every file of every commit, in every commit and tag
  message.
- **Private references to Maestro.** Its repository URLs, its slug and an issue
  reference into it became `Maestro`. The bare name stays.
- **Files removed from every commit.** The per-clone names list and the old
  Maestro onboarding document, which the previous change had already deleted
  from the tree.
- **Refs.** Every pull-request ref, every branch but `main` and every archive
  tag was deleted. The four `v*` tags were created again on their rewritten
  commits.
- **Identities were kept.** Author and committer addresses are as they were
  recorded: the human decided that rewriting them was not necessary.

Every commit before the rewrite changed its hash, and the tree of `main` is
unchanged except for one name in one decision record.

## Two exceptions to the rules of this directory

- **Hashes cited in the decision records were edited once**, to name the commit
  that replaced the one they cited, against "a later file supersedes an earlier
  one and never edits it". One cited tree, a wave-2 commit of
  `2026-10-20-feature-catalogue.md`, had no counterpart left and stays as
  written. The hashes in the evaluation baselines keep their pre-rewrite value,
  as recorded.
- **The `v*` tags were deleted and created again**, against "never moved or
  deleted" in `docs/release-tags.md`, because they pointed at pre-rewrite
  commits.

## What it means for a project

A project whose lock names a pre-rewrite commit meets a lineage refusal at its
next `make skeleton-update`, and passes it once with `/skeleton-sync` from a full
checkout (`docs/sync.md` § Updating from a pinned skeleton commit).

## Limits

- Edits that GitHub keeps for an issue, a pull request or a comment, and the
  names in the head branch of a pull request, can only be removed by GitHub
  itself. A request to its support is the route.
- A clone or a fork made before the rewrite keeps the old history.
