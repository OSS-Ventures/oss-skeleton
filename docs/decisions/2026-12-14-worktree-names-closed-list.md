# The guard's lot directory names are a closed list of two

Date: 2026-12-14. Reference: the Edit/Write guard, `.claude/hooks/dangerous-actions-blocker.sh`, `is_in_lot_worktree`.

**A closed list, not a free path.** The guard reads `WORKTREE_DIRS=(worktrees .worktrees)`
and nothing else: no key of `.skeleton/project.json` or any other committed file feeds it.
A committed file is one the agent can write, so a configured directory would turn the
path witness into a path the agent chose, and the exemption into one it could grant
itself. `allowlist-reach` holds the same two names as a mirror, and a test in the hook's
suite pins the two lists equal.

**The forge it keeps refused.** Git's registration alone is forgeable in two Writes:
`<repo>/config/.git` reading `gitdir: <repo>/.git/worktrees/config`, and
`<repo>/.git/worktrees/config/` holding `gitdir`, `commondir` and `HEAD`. Git then
reports a linked worktree at `<repo>/config`. The path witness is what refuses it,
because `config` is not a listed name. Both witnesses stay: the physical path under a
listed name, and the back-pointer in git's admin directory. A test pins this with the
repository itself and with `config/` as the project root.

**`.worktrees/` is accepted in every project, with no key.** An adopting project that
keeps its lots there gets the same secret-file exemption as one that uses `worktrees/`,
without opting in. The guard accepts the name before the rule text and `.claude/bin/lot`
learn it, which come in a later change.

**The root witness matches the segment anywhere in the path.** As it already did for
`worktrees/`, a project root sitting under `*/<name>/*` and carrying git's back-pointer
is exempt, whether or not the directory belongs to the main repository. A real linked
worktree at `~/.worktrees/<x>` opened as the session root is therefore exempt, though
the lot rule forbids that place. An agent cannot choose its own project root, so this
widens nothing it can reach.
