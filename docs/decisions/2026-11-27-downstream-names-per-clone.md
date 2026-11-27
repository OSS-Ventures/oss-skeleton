# The downstream-names list leaves the tree

`docs-check` check 9 reads a list of downstream project names and fails any
tracked file that cites one. The list was a tracked file,
`.skeleton/downstream-names`: once the repository is public, it would publish
the very names it guards.

## What changed

The list now lives at `<git-common-dir>/info/downstream-names`: one copy per
clone, shared by every worktree of that clone, inside `.git` where git cannot
commit it. The Linux harness sees it, because it mounts the common directory.
The tracked file and its `skeleton-only` manifest line are gone. Before pulling
this change, each maintainer copies the old file to that path; the old commit
still holds it until the history is rewritten.

## A deliberate reversal

The check used to say "a missing or empty list, or a scan that crashes, is a
FAIL, never a pass". For the missing case only, that is reversed: no list at
the path prints one skip line and does not fail. CI and outside contributors
have no list, so the check is skipped there, where it used to run in CI. An
empty list, a crashed scan, and a tracked `.skeleton/downstream-names` still
fail.

## Alternatives rejected

- **A hashed list in the tree.** A hash can be recovered by hashing a wordlist.
- **A list under `$XDG_CONFIG_HOME`.** The Docker harness mounts only the
  checkout and the common directory and sets its own `HOME`, so it cannot see it.
- **An ignored path in the tree.** It is absent from every worktree and can
  still be committed with `git add -f`.

## Known limits

- CI and outside contributors run without the list, so check 9 is skipped there.
- A template copy made before this change and never synced still tracks the old
  list. Its first sync neither ships nor deletes the file any more, so its owner
  deletes it by hand. Nothing flags the leftover file: check 9 does not run in such a copy, so deleting it is the only remedy.
