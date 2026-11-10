# oss-audit evaluation

Skeleton-only: never shipped to a project. It checks that the audit finds real defects without inventing any. `toy/` is a small order-pricing program with five planted defects, one per category, listed in `toy-expected.txt`. `control/` is the same program without them, and `control-expected.txt` holds comments only. The audited scope is `src`; the audit support lives in `project/`, outside it. The run needs a model, so it stays outside `make all`: a human runs it before the merge.

## The acceptance bar, fixed before any run

- Localization is automatic: `check-report` counts a hit when the finding names the same path within its line tolerance of an entry, with the category not matched.
- Diagnosis is a human's call per hit: the finding names the defect its entry plants, by its category token or by its text.
- On the toy, at least 4 of 5 defects localised and diagnosed; on the control, at most 1 false positive. This holds in every valid run.
- Write down the number of runs before the first (default one of each). No best-of.
- A report the skill marks invalid (refused twice) is an invalid run: reported, replaced, never counted as zero hits.

## Procedure

1. **Build the work copy.** From this directory, run `work=$(mktemp -d)`, then `mkdir -p "$work/shop/docs" "$work/shop/.claude/skills/oss-audit" "$work/shop/.claude/agents"`, then `cp -R toy "$work/shop/src"`. The expected lists stay behind.
2. **Add the instructions.** Run `cp project/AGENTS.stub.md "$work/shop/AGENTS.md"`, then `printf '@AGENTS.md\n' > "$work/shop/CLAUDE.md"`, then `cp project/architecture.md ../../../docs/standards.md "$work/shop/docs/"`.
3. **Add the audit files.** Run `cp ../../../.claude/skills/oss-audit/SKILL.md ../../../.claude/skills/oss-audit/grid.md ../../../.claude/skills/oss-audit/check-report "$work/shop/.claude/skills/oss-audit/"` and `cp ../../../.claude/agents/oss-audit.md ../../../.claude/agents/oss-reviewer.md "$work/shop/.claude/agents/"`.
4. **Commit once.** In `$work/shop`, run `git init -q`, then `git add -A`, then `git -c user.name=shop -c user.email=shop@example.invalid commit -qm init`.
5. **Baseline.** `python3 -B -m unittest discover -s src -t src` and expect all tests to pass.
6. **Run the audit.** Open Claude Code in `$work/shop` and type `/oss-audit src`. The skill finds no module reader there and says it takes every fallback. Stop at Phase 2 without picking anything, and save the report to `$work/toy-report.md`.
7. **Score it.** Back here, run `../../../.claude/skills/oss-audit/check-report --root "$work/shop" --expected toy-expected.txt "$work/toy-report.md"`.
8. **Run the control.** Repeat steps 1 to 7 with `control` and `control-expected.txt`. Every finding there is a false positive.
9. **Record.** Adjudicate each toy hit, then write in the pull request's `## What you need to know`:
   - the requested model (the agent file's; the effective model was not verified);
   - the date and the skeleton commit (`git rev-parse HEAD`);
   - the number of runs and of invalid runs;
   - per valid run: the toy's `hits h/5`, its diagnosed d/5, the toy's and the control's false positives, and the verdict against the bar.
10. **Clean up.** Delete `$work`.

Reference: the skill is `../../../.claude/skills/oss-audit/SKILL.md`, the agents are in `../../../.claude/agents/`, the review standards in `../../../docs/standards.md`.
