---
name: land
description: The procedure from a finished change to a merged one — the commit, the push, the pull request body with its plain French recap, and after the human merges, the issue's state, checklist and comment, then the cleanup. Use when about to commit, push, open or edit a pull request or an issue body, or when the human has merged one. It never merges a pull request itself. In an unattended run it never merges and follows the issue's brief for publishing.
---

# Land

**Unattended run:** § 10 holds: it never merges. Whether the runner or this skill pushes and opens the pull request is the runner's contract: follow the issue's brief and stop where it says.

The steps below are `AGENTS.md` § Pipeline, steps 7 to 10, as a procedure. The rules stay in `AGENTS.md` and win where this file disagrees: § 7. Commit, § 8. Push, § 9. PR and § 10. Land hold the one-line forms, and `docs/pipeline.md` § 10. Land, and `docs/pipeline.md` § What is not worth delegating, hold the reasons.

Before step 7 the source is frozen and the docs are written (`AGENTS.md` § 5. Freeze the source, § 6. Update docs). A change that is not finished goes back to review, never forward.

## 7. Commit

1. **A commit runs no `make all`**: the gate runs once, just before the pull request is marked ready, and only when `bash .github/scripts/local-gate check` says run (§ Ready for review below; `AGENTS.md` § Gate). `make harness` is never run in its place.
2. Be on the feature branch, **never on `main`** (`AGENTS.md` § Hooks: the Git hooks refuse it).
3. **Stage explicit paths, never `git add -A`**: `git add <path> <path>`, then read `git status` and `git diff --cached --stat` against what you meant to land.
4. **Never `--no-verify`**: the hooks are the point. A hook that fails is fixed or reported, never skipped.
5. Conventional-commit format: `feat:`, `fix:`, `refactor:`, `docs:`, `test:`, `chore:`, `perf:`, `ci:`. Write a multi-line message to a temp file and run `git commit -F <file>` rather than stacking `-m` flags. No attribution trailer, no issue-reference footer: the issue link belongs in the PR body (step 9), so a commit can be cherry-picked or reverted without a stale number.
6. A refactor lands in its own commit; a commit is one logical change.

## 8. Push

`git push -u origin <branch>`. `.githooks/pre-push` blocks `main`, `master` and `develop`, so changes land through a pull request. That guard is inert until `core.hooksPath` is set (`AGENTS.md` § Setup), so a clone that never ran the setup lines is not protected.

## 9. The PR

`gh pr create --draft --body-file <file>`, never an inline `--body` for anything multi-line. **The PR opens as a draft and is marked ready once** (§ Ready for review): a review cycle and any fixes all push to the draft. The title is meaningful and in English. The body is a plain French recap, then the detail in English only. The recap is for a human who reads no code: it is what they decide on.

### The recap

```markdown
## Récap en français
- **Ce que ça change** : <what a user or a developer sees differently>
- **Pourquoi** : <the reason, in plain words>
- **Comment le voir** : <where to look, or how to try it>
- **À savoir** : <what a human must do, and the residual risks that matter> | rien
```

- **The heading is the body's very first line**, nothing before it, and the recap ends at the next `## ` heading.
- **A PR's labels are exactly** Ce que ça change, Pourquoi, Comment le voir, À savoir, in that order. **An issue's, a lot's and a decision issue's** are Pourquoi, Ce que ça fera, Comment on saura que c'est fait, À savoir. **An epic** adds `- **Lots** :` after them, then one `  - #<n> — <plain sentence>` line per lot its `## Tasks` names.
- **One physical line per bullet**, one space or no-break space before the colon and one space after it, and four to eight lines in all — an epic's lot lines apart. One optional `*…*` snapshot line may close it.
- **Plain means no heading line and no backtick** inside the recap; nothing more is checked.
- **The recap is mandatory everywhere.** A change nobody will see writes `- **Ce que ça change** : rien de visible — <plain reason>`. A PR whose recap could not be written carries one line, `Récap indisponible : <reason>`, and nothing else in it.
- **Anything in `## Limitations` or `## What you need to know` that a human must act on, or a residual risk that matters, is also under « À savoir »** — a recap that hides the risk the detail admits is the failure this rule exists for.

`.github/scripts/recap.py` is the grammar. Check the body before it is filed: `python3 -I .github/scripts/recap.py --profile pr <file>`, and `--profile issue` or `--profile epic` for an issue body. A body written before this format, in English then French under a `## 🇫🇷 Français` heading, is accepted with a warning on an issue already filed and never rewritten in bulk; a body written now never uses it, and `.github/scripts/recap.py` refuses it.

### The English detail

**Three sections are required** in the English detail of a PR:

| Section | Holds |
| ------- | ----- |
| `## Next steps` | What is not done, and who does it next |
| `## What you need to know` | What the reader would otherwise find out the hard way |
| `## Limitations` | What this does not do, what was not verified, what is known broken |

**"None" is a valid answer, and it is written out** — an absent heading is ambiguous between "nothing to say" and "forgot". `## Limitations` is the one to keep honest: anything not covered, and anything claimed but not verified, belongs there rather than in a sentence phrased to survive a skim.

**A PR that changes behaviour may add an optional `## How to test`**: numbered steps a reviewer can replay, each with what you saw when you ran it. Not required, and the three sections above stay as they are.

### Linking the issue

**A PR that has an issue links it**, in its body. A fix or small feature that never needed one links nothing and says so in a line.

- `Closes #<n>` on the PR that finishes the plan.
- `Refs #<n>` on a PR that only advances it. `Closes` on a partial PR shuts the record while the work is half done, and the PRs that follow have nothing left to hang off.

**Then name the tasks it delivers**, on the line after the link — the issue's checklist items, in the words the issue uses:

```markdown
Refs #<n> — delivers "<one checklist item, in the issue's words>" and "<the next>"
```

One line, **never a copy of the checklist**: the issue holds the list, the PR says which of it just landed, and step 10 ticks from that line. A PR that delivers no whole task says that instead — a sign the task was cut too coarse.

### Ready for review

Run once, when no review cycle is owed. The order is: commit and push the final draft, ask `local-gate` and run it on that head when it says so, wait for the head's draft-era runs, check it is still the pull request's head, post the attestation only if this run recorded one, then mark it ready. Update from the default branch before that last push; a default branch that moves after the run is left to CI, never chased with a second run.

**In the tags-only mode** (`release_tags.skip_pull_requests` is `true`), GitHub tests no pull request, so the local gate runs on every one and this section posts the merge lock's status, skeleton/local-gate. It applies when the line `local-gate check` or `run` printed last carries the token: read the last match of `release_tags\.skip_pull_requests ([a-z-]+):`. A line without the token is the default mode, and the steps below read as written. `bash .github/scripts/local-gate` names every code in its header, the one owner of their meaning; the steps say what to do on each.

1. **Push the final draft, and name its head.** Commit and push everything, so `git status --short` prints nothing: an untracked scratch file is part of the tree the gate records. Note the head: `HEAD_SHA=$(git rev-parse HEAD)`.
2. **Ask whether a local gate is worth it, and run it at most once**: `bash .github/scripts/local-gate check` prints one line. On `run:` (exit 0), run `bash .github/scripts/local-gate run` and report what it printed, the coverage number included (`docs/project-json.md` § Running the gate locally before ready). Exit 0: `make all` passed and recorded this tree; post it at step 5. Exit 3: `make all` failed; a red target is fixed, committed and pushed, and this section starts again, while a `harness-linux` refusal for want of Docker is no fault of the change: quote it and go on as below. Any other exit, or `skip:` or `cannot tell:` from `check`: no local gate counts. Quote the line, post nothing, and go on: CI runs everything when it is marked ready, except when the line says CI has no `make all` job, where `make all` runs nowhere unless you run it by hand.

   **In the mode, resolve the pull request's base once, before `check`, `run` and `post`**: `BASE_OID=$(gh pr view --json baseRefOid --jq .baseRefOid) && [[ $BASE_OID =~ ^[0-9a-f]{40}$ ]] && git fetch origin "$BASE_OID"`, and carry the printed `$BASE_OID` as a value: an `export` does not survive to the next command of an agent session. The id must be non-empty 40-hex and fetched; on any failure stop and quote the line, and when the fetch fails (a base repository that is not `origin`) stop the local path: the pull request takes the on-demand run. Then give it as a prefix on the same command line, each time: `SKELETON_FLAKE_BASE=<oid> bash .github/scripts/local-gate check`, the same for `run`, and `SKELETON_FLAKE_BASE=<oid> bash .github/scripts/gate-attest post <sha>`, because `post` re-asks `check` and a different base is a different comparison. `local-gate` refuses a set but empty `SKELETON_FLAKE_BASE`, and without one it falls back to the remote's default branch, which is wrong for a pull request on another base.

   **With the token, act on its code.** `fresh` (also when its reason says make all already passed and only the flake check runs): run `bash .github/scripts/local-gate run`. `recorded`: go on to step 3, then step 4, and post (step 5) only if the `HEAD` the line ends with is `$HEAD_SHA`. `dirty`: commit, push and start again. `locked`: wait, then `check` again, never a second `make all`. `red`: fix, commit, push and start again; when the line names the flake check, the local gate in the mode includes it (`make flake-check` on the tests this pull request adds or changes, run before `make all`, so a red one records nothing and nothing is posted): the fix is the flaky test itself, made deterministic, never weakened, skipped or retried away. `unrecorded`, `no-docker`: the on-demand run, below. `no-linux-harness`: stop and say to add `harness-linux` to `PARALLEL`. `not-ready`, `config`: stop and quote the line. `git`: stop and quote the line, except that when `gate-attest tree` refused it is the on-demand run. On the exit 0 of `run`, its last line is `recorded`, and the post is step 5.

   **The on-demand run**: report `gh workflow run gate-on-demand.yml --ref <default branch> -f pull_request=<n>`, for someone with write access to start; never dispatch it yourself. For a Maestro pull request a human pushed to it applies as for any other; for one nobody pushed to, report the administrator bypass while Maestro posts no status.
3. **Wait for the draft-era run of the last push, of every workflow that will run for this head.** Never mark ready before each has appeared: a workflow that mirrors drafts masks its ready run the same way `.github/workflows/gate.yml` does. List them with `python3 -I .github/scripts/pr-workflows "$(gh pr view --json baseRefName --jq .baseRefName)"` (one file name per line: the workflows that trigger on `pull_request` or `pull_request_target` and start for every push to that base branch); always add `.github/workflows/gate.yml` even when the list omits it. For each file, poll until this prints 1 or more, for a few minutes at most:

   ```bash
   gh run list --workflow <file> --commit "$(git rev-parse HEAD)" --json databaseId --jq length
   ```

   If the helper exits 2 it could not decide (it names why on stderr): say so and wait for `.github/workflows/gate.yml` alone. In the mode, wait only for the files `pr-workflows` lists and never add `.github/workflows/gate.yml`; on exit 2 say so and wait for nothing. If any listed file shows no run after the wait, stop and report which file has none (the draft-era run is what keeps the ready run's checks from being masked), never mark ready past it. **Not covered by this wait**, said so rather than hidden: a workflow with a `paths` or `paths-ignore` filter, or whose `types` list lacks `synchronize`, may start for this head yet is not listed, so its draft-era run can still mask its ready run; and a `pull_request_target` workflow is judged from this branch's copy while GitHub runs the base branch's, so a pull request that adds, edits or deletes one is decided from the wrong file (a new one makes the wait stop, a weakened one is missed).

4. **Check it is still the pull request's head**: `gh pr view --json headRefOid --jq .headRefOid` and `git rev-parse HEAD` both print `$HEAD_SHA`. If either does not, post nothing: CI runs everything. In the mode a moved head posts nothing and starts again on the new head.
5. **Post the local gate's verdict, only after step 2's run exited 0 on `$HEAD_SHA`**: `bash .github/scripts/gate-attest post "$HEAD_SHA"`. Exit 0 posted it. Exit 1 means there is nothing to attest, so CI runs everything: that is not an error, go on. In the mode the post follows run exit 0 (`recorded`), or a `recorded` check whose `HEAD` is `$HEAD_SHA`; a refused post goes to the on-demand run, unless the reason is "push it first" or "the worktree is not clean at": then push or commit as it says, and start again from step 1. Never post after a skip, a held lock, a `cannot tell` or a run that recorded nothing: `post` publishes any record it finds for the tree, whichever run wrote it. `make all` recorded the verdict itself (`gate-attest begin` and `record`, which need `--run <id>`, are driven by `skeleton.mk`), and you never call them.
6. **Mark it ready**: `gh pr ready <n>`. It is never undone, and nothing else marks it: `full-review` pushes its fixes to the draft. In the mode, after the post or after the on-demand report. A push after ready runs steps 1, 2, 4 and 5 again.

A config-only or docs-only chore (a `.maestro.yml` tweak, a typo) rides with the next pull request, or with one batch pull request a day, never a pull request of its own.

## 10. After the merge

**Never merge the PR. The human does, and only when they say so.** "Finish up", "wrap up", "land it", "ship it" or a green PR is **not** an instruction to merge: only an explicit instruction to merge this PR is. When the work is done, report the PR and stop. A standing "merge it when it's green" lasts for the change it was given for, not the next one. Closing a PR is the human's too.

Once the human has merged, a delivered plan leaves no open issue. Three things happen to every issue the merge touched, and only the first by itself:

1. **Its state.** `Closes #<n>` closes it on merge; `Refs #<n>` closes nothing. Read the issue against what actually shipped, not how done the work feels — fully delivered, close it; work remaining, leave it open. A `Closes` that should have been a `Refs` shuts a live plan with no warning: reopening it is part of this step.
2. **Its checklist.** Tick the tasks the PR's body named (step 9), and only those.
3. **Its comment.** Always, closed or open: one short paragraph — what landed, which PRs delivered it, what the plan promised that was dropped or deferred and why, and on an issue staying open, what is left. A state change says the issue ended, never what landed.

```bash
gh issue comment <n> --body-file <file>          # already closed by `Closes`, or staying open
gh issue close   <n> --comment "$(cat <file>)"   # you are the one closing it, after `Refs`
```

`gh issue close` has no `--body-file`, so the second is inline — the body is still written to a file first.

### Cleanup

Clean up in the same sitting, whoever merged: a merged PR leaves the feature branch behind.

```bash
git push origin --delete <feature-branch>
```

If the project builds in lots, the merge also leaves every `lot/*` branch and worktree it spawned; `make lot-list` shows them and `make lot-remove name=<slug>` removes one (see `AGENTS.md` § 10. Land). A stale worktree holds real credentials.

### After a deploy

After a deploy, only the project's post-deploy runbook runs, when `AGENTS.md` § Project, in its post-deploy runbook field, names one. A merge, a green PR or a built image is not a deploy: wait for that deploy's own success status on the environment the runbook names, and show it with the first request. Each state-changing step (a migration, a reseed, a cache purge, a rollback) runs only on the human's go for that step, unless the field lists that environment under `no go on:`. A step that does not say how to verify it, why running it twice is safe and how to roll it back does not run; a failed check stops the run and is reported. A step is a data operation against the deployed app, never a change to a Terraform-managed resource (the Infrastructure section of `AGENTS.md`). `none`, a missing field or a placeholder means nothing runs. The cleanup above does not wait for a deploy.
