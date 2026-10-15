# Decisions: one file each, and the old log frozen

Every decision used to be appended to `docs/decisions.md`. Two concurrent pull
requests that each added an entry conflicted at the end of that file, and so did
every pair after them.

`.gitattributes` could not fix it: `merge=union` is honoured by a local merge
and ignored by GitHub's server-side merge, which is the one that lands a pull
request.

## What replaced it

New decisions go one file each in `docs/decisions/`, named by the day they are
written. The directory listing is the index; the file name is not checked, though docs-check
still checks the section pointers and backticked doc paths inside every
`docs/*/*.md` file. `docs/decisions.md` is frozen as an archive: its entries are
untouched and no entry is added to it.

## What was rejected

Splitting the archive itself into one file per entry:

- A sync retires a file by deleting it where it can prove it unchanged, but a
  project copied from the template and never synced has no lock, so its
  `docs/decisions.md` would stay in place with `--check` red until a human
  deleted it.
- Dated names for the old entries would be a silent choice: an entry's author
  date and its committer date differ.
- The entries refer to each other as "above" and "below"; splitting them would
  mean rewriting history prose.

Freezing gives the same concurrency result and asks nothing of a project.
