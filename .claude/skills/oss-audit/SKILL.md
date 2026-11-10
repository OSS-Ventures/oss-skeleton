---
name: oss-audit
description: >
  Use when the user types /oss-audit followed by a path, or explicitly asks in
  this session for an audit of named existing code, unchanged since its last
  commit: it frames the audit, has the read-only oss-audit agent find defects,
  stops for the human's choice, then binds the refactor that follows to a
  contract and an objective stop. Not for a diff, which is oss-reviewer's job,
  and not for an incidental mention of an audit. It never starts in an
  unattended run (Maestro, CI, claude -p).
---

# oss-audit

**Unattended run:** with no human to answer, the run stops before Phase 1: it reads nothing beyond the argument and edits nothing.

This skill audits existing, unchanged code under one scope. A diff is oss-reviewer's job, and oss-reviewer skips unchanged code (`.claude/agents/oss-reviewer.md` § Skip these). It returns a report in the grammar of `grid.md` § The report, which lives beside this file with the categories and the measures. The report is never committed.

The agent applies `.claude/agents/oss-reviewer.md` § The pre-report gate and borrows from § Output only its severity vocabulary (🔴 / 🟡 / 💡) and its rule to justify every severity. The grammar of `grid.md` § The report replaces § Output's per-finding lines, summary table, verdict and closing scope line.

## 0. Frame

- **Launch discipline.** Proceed only when the human explicitly asked, in this attended session, for an audit of named code (`/oss-audit <path>` or those words). An unattended run stops before Phase 1. This discipline is prose: nothing technical stops an agent that starts the skill on an incidental mention of an audit.
- **Scope.** The scope is the required argument. With none, ask and do not start. It never defaults to the whole repository; `.` is accepted only when the human typed it. Normalize it: relative to the repo root, free of `..`, no trailing slash, and holding at least one file that `git ls-files -- <scope>` lists.
- **Verification launch.** When the human says this launch is the verification pass of a refactor and gives the base commit, record it as `<base>`: the commit the refactor started from (for a pull request, `git merge-base <default branch> HEAD`), never the issue's `Audit commit:`, which serves only the stale check of § 2. The scope is then one path the human types that holds the touched files and their callers (`.` is accepted when the human types it); a regression in a caller outside it is invisible to the pass.
- **Root and commit.** Record the absolute root (`git rev-parse --show-toplevel`) and `git rev-parse HEAD`.
- **Dirty scope.** When `git status --porcelain -- <scope>` is non-empty, refuse and ask the human to commit or stash. Never stash for them.
- **Modules.** `python3 -I .skeleton/features selected` says which of lots, maestro, tdd and codegraph are on. Never infer a module from file presence: `.claude/bin/lot` ships even with lots off. When the reader is absent or exits non-zero, say so, quote the last stderr line, and take every module's fallback (§ Guardrails). Conventions is not a module the reader decides: read AGENTS.md § Conventions yourself. A real section is used as the project states it. A stub means no threshold is available: the audit still runs, names the missing thresholds in `Not checked:` and judges no size or nesting finding.
- **Baseline.** The command comes from AGENTS.md § Project or the Makefile; otherwise ask. The counts come from the runner's summary: `Baseline: <command> — passed=<n> failed=<n>`. With no command, the line is `Baseline: not run — <reason>`. Failing tests are recorded by name in the message that shows the baseline to the human, carried by the refactor issues' briefs, and never written into the report. Each red test becomes its own issue and is never fixed in this run. A red baseline does not stop the audit (Phases 1 and 2), which commits nothing; it keeps the refactor from committing until the gate is green.
- **Assumed load.** One line, read from AGENTS.md § Project or the project's architecture doc, otherwise asked.
- **Unobservable code.** Code whose behaviour no test or command can observe is marked deferred, never restructured.

## 1. Find

1. Main runs the commands of `grid.md` § Measures at the root (its touched-files measure only on a verification launch), with codegraph when the codegraph module is selected and `.codegraph/` exists, grep otherwise.
2. Main spawns `subagent_type: "oss-audit"` with a prompt and nothing else. The prompt is, in this order:

   ```
   Root: <absolute path of the audited checkout>
   Commit: <HEAD sha>
   Scope: <normalized scope>
   Baseline: <the Baseline line's value>
   Assumed load: <one line>
   Measures:
   <each grid.md § Measures output under the command that produced it>
   ```

3. **Model.** The model is the agent file's `opus`, as a request: the spawn passes no `model` argument, so nothing lowers it. Report the requested model and say the effective model was not verified.
4. **Unavailable agent type.** Stop and tell the human to start a new session or run `/reload-skills`. Never fall back to a general-purpose agent.
5. **Validation.** Write the answer to a file in a temporary directory outside the repository, never under the checkout or `worktrees/`, and delete it at the end of the run: it holds code excerpts. Run `python3 -I .claude/skills/oss-audit/check-report --root <absolute root> <file>`. Check that the report's `Scope:` equals the normalized scope; a mismatch counts as a refusal.
6. **Refusals.** A refused report goes back to the agent once, with check-report's lines. Refused again, it is shown to the human with those lines and marked invalid.
7. On an ordinary launch, `Triage: none` ends the run once the report is shown. On a verification launch the sort of § 2 (the three-way rule of § The objective stop) runs first, whatever the triage.

## 2. The human's choice

- **Stale check.** Before acting on a report held across the pause, check that HEAD still equals the recorded commit and that the scope is clean. Otherwise the report is stale: say so, and re-run Phase 1 only on the human's word.
- Show the report and stop.
- **On a verification launch there is no pick and no grouping.** Main sorts the findings by the three-way rule of § The objective stop (a finding citing a line `git diff -U0 <base>...HEAD` added or moved, or the line immediately next to a hunk it deleted, is a regression and voids completion; a security finding stops delivery; anything else is pre-existing debt for the next issue) and reports the result. A regression is never an ordinary pickable finding on that launch. The bullets below are for an ordinary launch.
- A security finding is handled first, alone, under AGENTS.md § Security. No other finding is picked until it is handled.
- The human picks findings by number. Nothing picked ends the run.
- **Grouping.** Group the picked findings into coherent changes with exclusive file ownership. Two findings that touch one file share a change, and one finding may need several expand-contract units. A finding is never equated with a lot: `/specify` draws the lot boundaries. Every lot or issue quotes each finding it implements, with the files that finding names, and every picked finding maps to at least one lot or issue.
- **Direction.** Write five lines: the scope, the behaviour invariants, the target owner of each rule, what is out of scope, and the grouping.
- **Hand-off.** When maestro is selected, the picked findings (quoted word for word), the direction and § The refactor contract go to `/specify`. Otherwise write the step-1 plan (`docs/pipeline.md` § 1. Spec) and file the issue by hand. The issue is the record; the report is never committed. The contract is written into each refactor issue's brief, because a builder reads the issue and not this skill. Each refactor issue also carries the line `Audit commit: <sha>`, the HEAD recorded in § 0, for the stale check of the later verification.

## The refactor contract

- **One change per lot.** Each coherent change is one lot, in its own worktree (`make lot` when lots is selected, `docs/lots.md` § Worktrees and isolation). Without lots, one change at a time on the branch.
- **Characterize first.** Where the code is untested, a `test:` commit characterizes it first. That commit is green on the base commit, so it is reviewed against the original code. Then a `refactor:` commit with no behaviour change.
- **Tests are preserved across the whole selected change, whatever a commit's subject.** No test is deleted. No assertion is changed or weakened, in the `test:` commit too. The only test line that may change is an import following moved code. The coverage floor holds (`docs/standards.md` § TDD). An intentional behaviour change is its own `fix:` issue.
- **Moved code keeps its guards**: its error handling and validation.
- **No dangling caller.** Before the commit, codegraph impact (when selected and indexed) or grep confirms that no caller is left dangling.
- **A bug found on the way** gets a separate issue with `## Reproduction` and a `fix:` commit carrying its two inputs (`docs/standards.md` § A fix lands two inputs).
- **Pass order inside a lot:** dead code, then names and constants, then functions and nesting, then file and feature boundaries, then one owner per rule.
- **Large cross-cutting refactors** are expand-contract (`docs/lots.md` § Planning in lots). The contract step is its own unit, filed after the migration merges.
- **Review.** The review is by oss-reviewer, never the builder. The caller passes, in the review prompt, the refactor-contract line: the base range, then one numbered line per finding the change implements, each as the issue states it, with the files it names. Its form is owned by `.claude/agents/oss-reviewer.md` § Checklist. A `refactor:` commit reviewed without that line gets only the no-behaviour-change check.
- **A red lot** does not merge, and its findings become `deferred`.

## The objective stop

- **Who runs it, and when.** This skill's run ends at the hand-off of § 2. The contract and the stop are carried by the refactor issues' briefs, and the builders and the integrator apply them. The one verification pass below is a second launch (§ 0, Verification launch): once the refactor is built and gated, the human launches `/oss-audit <scope>` on the new HEAD, says it is the verification pass and gives the commit the refactor started from as `<base>` (§ 0). That launch is the pass; it takes no pick (§ 2) and sorts its findings itself.
- **Final status.** Every picked finding ends in exactly one of:
  - fixed, with its SHA;
  - an issue;
  - deferred, with a reason;
  - blocked, via `## Questions`;
  - a bug filed with `## Reproduction`;
  - security, handled under AGENTS.md § Security;
  - not observable, so deferred.
- **The gate.** `make all` is green on the committed tree, with no exception but AGENTS.md § Gate's documented one. Baseline failures are tracked by test name, never by count. A baseline failure may defer a finding but never makes a red gate acceptable.
- **One post-build verification pass.** The agent runs over the scope typed on the verification launch at the new HEAD, reading first the files `git diff --name-only <base>...HEAD` lists.
  - A finding that cites a line the selected change added or moved (`git diff -U0 <base>...HEAD`), or the line immediately next to a hunk it deleted, is a regression. Completion is void, and the change goes back to review under AGENTS.md § Review cycle, within its caps.
  - A security finding stops delivery.
  - Anything else is pre-existing debt, for the next issue.
  - The pass neither replaces nor resets the review budgets. There is no second pass.
- **Measures.** Before and after are measured with the same commands (`grid.md` § Measures), reported with their command, and never set as a target.

## Guardrails

- No report or plan is committed.
- No unpinned `npx`, and no hook outside the repository.
- Thresholds are referenced, never copied.
- A security finding is handled first under AGENTS.md § Security (stop, fix, rotate any exposed secret), and no other work proceeds until it is.
- Only picked findings are refactored.
- **Fallbacks:**
  - lots off: one change at a time on the branch;
  - maestro off: the step-1 plan, and an issue filed by hand;
  - tdd off: the characterization rule stands, as this skill's own;
  - codegraph off or no `.codegraph/`: grep.
