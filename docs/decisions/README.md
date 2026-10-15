# Decisions — what was tried, what replaced it, and why

This directory is the skeleton's own and is never synced into a project: a
project keeps its own decisions doc (its § Project names it).

`AGENTS.md` states rules and stays lean. This directory holds the history
behind them: the version that failed, the measurement that showed it, and what
was put in its place. A reader who wants the rule does not need to come here.

- **One file per decision**, named `YYYY-MM-DD-<slug>.md`: the day it is
  written, then a short kebab-case slug.
- **The directory listing is the index.** There is no hand-kept list: a list
  every pull request appends to is the conflict this layout removes.
- **A later file supersedes an earlier one and never edits it.**
- Decisions recorded before this directory existed are in the closed archive,
  [`../decisions.md`](../decisions.md).
