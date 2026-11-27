# Open source under MIT: three root files, one shipped notice

The human asked to open-source the skeleton under an MIT licence, keeping the
references to OSS Ventures.

## Decided (defaults to validate)

- **P1, the copyright line is `Copyright (c) 2026 OSS Ventures`.** The year is
  that of the first commit.
- **P2, `SECURITY.md` names GitHub private vulnerability reporting and no email
  address.** An address in a public file draws spam and has no owner.
- **P3, `CONTRIBUTING.md` carries the six rules a contributor trips on** (fork
  remote, hooks, tags-only merge, recap, licence, security), with no Maestro
  detail, which a contributor never meets.
- **P4, contributions are accepted under the repository's MIT licence**, with no
  separate contributor agreement.

`LICENSE`, `CONTRIBUTING.md` and `SECURITY.md` are `skeleton-only`: tracked
here, never shipped, so a template copy loses them at its first sync. The notice
still ships as `.skeleton/LICENSE`, a byte copy of `LICENSE`, through the
existing `owned .skeleton/` line, because MIT asks for the notice with
"substantial portions" and the owned files a sync copies are such portions. A
test keeps the two files identical.

## Rejected

- **A root `LICENSE` left unmanaged, like the README.** A template copy would
  show MIT at its root, as if the project's own code were MIT-licensed.
- **A skeleton-only root `LICENSE` with no shipped copy.** Synced files would
  carry no notice.

## Known limits, none fixed here

- **A "kept" line on every sync.** A project that tracks its own `LICENSE`,
  `CONTRIBUTING.md` or `SECURITY.md` gets one `sync: kept <path>` line per file
  on every sync and a `would keep:` line in `--preview`, because the
  skeleton-only preflight runs with or without a lock. Silencing it for a
  locked project is a `.skeleton/sync` change.
- **An identical `LICENSE` is deleted.** A project whose own `LICENSE` matches
  the skeleton's byte for byte, and which no lock records, loses it at its next
  sync; the output and the diff name it.
- **The summary line is incomplete.** The sync's summary of removed
  skeleton-only files still describes them as "its decision history, test
  suites and fixtures".
- **A template copy's README is listed.** Until it is replaced, it is the
  skeleton's own and cites the three files, so the first sync lists those lines
  among the project's own files that cite removed paths. They are named only.

See `docs/sync.md` § Who owns each file for the skeleton-only kind.
