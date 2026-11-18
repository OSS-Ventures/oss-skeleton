# The gate runs once, before ready, not before every commit

`make all` ran before every commit, on the tree being committed, and CI replayed
it on the pull request. A Mac with no Docker could not commit at all, because the
gate's Linux harness refuses to run there.

## What was decided

The owner's words, verbatim: « Une fois par PR, avant « prêt », seulement si ça
vaut le coup » (for every project) and « Tout d'un coup, règle comprise » (the
script and the rule in one pull request, without waiting for a real GitHub
canary). Earlier, in the same direction: « …faire tourner le gate comme maestro
en local (mais VRAIMENT que quand necessaire) ».

- **The rule** (the gate-once-before-ready unit's R1 and R2): a commit runs no
  `make all`; locally, `make all` runs only through `local-gate run`, just before
  ready, never twice on one unchanged tree, never two at once.
- **`local-gate`**: `check` is advisory; `run` takes one lock per clone, runs
  plain `make all` and reports whether `gate-attest` recorded the tree.
- **The guarantee**: one successful recorded run per unchanged tree, never two at
  once in one clone.
- **The `land` sequence**: push first, run on that head, wait, check the head,
  post only after a run that recorded it, then ready.
- **Planner defaults, each overturnable**:
  - `check` says skip with `skip_when_attested` off;
  - one lock per clone, not per machine;
  - no docs-only rule and no toolchain check;
  - a record left by an earlier run is never posted by `land`;
  - exit 4;
  - the new scenario id `no-gate-on-commit`, with the old scenario retired
    through the ledger group `gate-before-commit`;
  - module meanings refreshed with no rev bump;
  - the full-review heading renamed.

## What it reverses

The per-commit rule. Its reasoning stays as written in `docs/decisions.md`, under
`AGENTS.md` cut to the rules: the reasoning that left it, in the passage "Why the
gate is not a Git hook" ("a full CI replay on every commit makes committing
slow"), is never edited. The old § Gate sentence "a gate run three times per
commit is a gate people start skipping" goes with it.

## What it costs

- No local run on this skeleton or on any project with the switch off, so
  harness failures surface in CI at ready.
- A Mac arm64 run is not CI's amd64 run.
- GitHub's acceptance of an attestation is unproven, and the owner shipped
  anyway, with the first real pull request as the canary.
- The attestable share was measured only downstream (about 30 %, and 67 %
  touching a harness input, partly through the `skeleton-only docs/decisions/`
  manifest entry, fixed in its own pull request).
- Every project's next sync needs `--retire gate-before-commit`.

## Rollback

Revert the pull request. Each project's next sync restores the old rule and
scenario.
