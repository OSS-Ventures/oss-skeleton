# Local gates run several at once, one per worktree, up to the machine's slots

`local-gate run` held one lock per clone, so one local gate ran at a time in
each clone and several ready pull requests waited their turn for hours.

## What was decided

- **Slots per clone.** A run takes one of N slots of its clone, `SLOTS_DEFAULT=3`
  when nothing is set. A machine sets N once with
  `git config --global skeleton.localGateSlots <n>`, a whole number from 1 to 16,
  read from the global scope only.
- **Never two on one worktree.** A second lock, in the worktree's git dir, keeps
  two runs from gating one worktree at once.
- **No wait.** A run with no free slot, or on a worktree already being gated,
  says skip at once.

The owner's words, verbatim, about "one gate at a time per clone on your Mac":
« non je veux pas ca, c'etait mon ancien mac ca, on peut au moins faire 4/5 sur ce mac ».
Asked whether the limit is per project or per machine: « Par projet, tu mets 3 ».

## What it reverses

Of `2026-11-18-gate-once-before-ready.md`: "never two at once" (it is now never
two on one worktree, and at most N in a clone) and "one lock per clone" (it is
now N slots plus a worktree lock). That file is never edited.

## The condition, now on every machine by default

A project's gate targets must not contend across worktrees for a real resource:
a fixed port, a shared database or schema, a Docker container, volume or network
name, or a fixed path outside the worktree. The skeleton's own targets meet it
(`harness-linux` names no container and runs by image ID; `gate-attest` notes per
worktree git dir and records by tree). Nothing checks the condition. A machine
where it fails sets the key to 1.

## Rejected

- One pool per machine.
- An environment variable.
- `.skeleton/project.json`.
- A file under `~`.
- A blocking wait.
- A default of 1.

## Limits

- Two worktrees at one tree can both run: a wasted run, safe, records are keyed
  by tree.
- The pool is per clone, so the total across clones and projects on one machine
  is not bounded. The owner chose this knowingly.

## Rollback

Set `git config --global skeleton.localGateSlots 1` on a machine, or revert the
pull request for everyone.
