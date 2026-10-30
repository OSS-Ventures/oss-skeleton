---
name: land
description: The procedure from a finished, gated change to a merged one — the commit, the push, the pull request body with its plain French recap, and after the human merges, the issue's state, checklist and comment, then the cleanup. Use when about to commit, push, open or edit a pull request or an issue body, or when the human has merged one. It never merges a pull request itself. In an unattended run it never merges and follows the issue's brief for publishing.
---

# Land — Codex

**Unattended run:** § 10 holds: it never merges. Whether the runner or this skill pushes and opens the pull request is the runner's contract: follow the issue's brief and stop where it says.

**Never run this skill when the environment variable `CODEX_RUN_ACTIVE` is set** (`printenv CODEX_RUN_ACTIVE`): `.claude/bin/codex-run` launched you to review, answer or challenge, and that is the whole task. A skill started from inside a `codex-run` run is a Codex run launching itself.

The procedure is the same one Claude Code follows, and it lives in `.claude/skills/land/SKILL.md`: read that file now, it is plain text and names no tool you lack. `AGENTS.md` § Pipeline, steps 7 to 10, holds the rules and win over it. This adapter lists only the commands, run by you directly, one at a time.

1. `make all` on the tree you are about to commit; report what it printed. If it cannot run, do not commit: tell the human.
2. `git branch --show-current` is not `main`. Then `git add <path> <path>` with explicit paths, never `-A`, and as its own command `git commit -F <file>` with a conventional-commit message written to the file first. Never `--no-verify`.
3. `git push -u origin <branch>`.
4. Write the PR body to a file: it opens with `## Récap en français`, then the English detail with `## Next steps`, `## What you need to know` and `## Limitations`, and the issue link (`Closes #<n>` when it finishes the plan, `Refs #<n>` otherwise) with, on the next line, the tasks it delivers in the issue's words. The labels and the grammar are in `.claude/skills/land/SKILL.md` § The recap. Check it with `python3 -I .github/scripts/recap.py --profile pr <file>`, then `gh pr create --draft --body-file <file>`.
5. Once, when no review cycle is owed, and after the push of the final `make all` commit: wait for the draft-era run of every workflow that will run for this head: `python3 -I .github/scripts/pr-workflows "$(gh pr view --json baseRefName --jq .baseRefName)"` lists them (always add `.github/workflows/gate.yml`; exit 2 means it could not decide, so say so and wait for it alone; a workflow with a `paths` or `paths-ignore` filter, or without `synchronize` in its `types`, is not listed and stays exposed; `pull_request_target` workflows are listed like `pull_request` ones, but judged from this branch's copy while GitHub runs the base's: a pull request that touches one is decided from the wrong file), and for each file `gh run list --workflow <file> --commit "$(git rev-parse HEAD)" --json databaseId --jq length` must print at least 1 (a few minutes at most: if any file shows no run, stop and report which one, never mark ready past it), run `bash .github/scripts/gate-attest post` (exit 1 means CI runs everything, not an error), then `gh pr ready <n>`, never undone (`.claude/skills/land/SKILL.md` § Ready for review). A config-only or docs-only chore rides with the next pull request, never one of its own.
6. Stop. The human merges, and only on an explicit instruction to merge this pull request.
7. After the merge: read each touched issue against what shipped, tick the tasks the PR named, then `gh issue comment <n> --body-file <file>` (or `gh issue close <n> --comment "$(cat <file>)"` after a `Refs`), and `git push origin --delete <feature-branch>`.
