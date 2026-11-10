# oss-audit grid

What the `oss-audit` agent judges and how it reports: the categories, the frozen report grammar, the measures main runs and the read budget. `SKILL.md` is the procedure; this file is its annex and the grammar's owner. The agent applies `.claude/agents/oss-reviewer.md` § The pre-report gate before it reports and writes its answer in the grammar below. It borrows from that file's § Output only the severity vocabulary (🔴 / 🟡 / 💡) and the rule to justify every severity; this grammar replaces § Output's per-finding lines, summary table, verdict and closing scope line.

## Categories

The criterion for the first two is one question: should these pieces change together? The deep module, the seam and the deletion test are defined in `docs/standards.md` § Conventions and not redefined here.

- `hidden-link`: pieces that should change together and nothing ties them. Evidence: the pieces, the change that would touch all of them, and the place where nothing enforces it (a shared literal, a mirrored rule, a parallel branch).
- `needless-link`: pieces that should not change together and something ties them. Evidence: the deletion test (`docs/standards.md` § Conventions) applied to the link, and why every caller is no worse off.
- `dependency-direction`: a dependency pointing from a stable or inner piece to an unstable or outer one, or a feature reaching into another's internals (AGENTS.md § Conventions). Evidence: the import or call, both ends.
- `special-case`: a branch that handles one caller, one tenant or one input by name instead of by the rule that covers it. Evidence: the branch and the general rule it duplicates or sidesteps.
- `unowned-workaround`: a comment marking a workaround that breaks the workaround rule of `docs/standards.md` § Conventions, because it lacks the problem it works around or the condition for its removal. Evidence: the comment and which of the two it lacks.
- `security`: see AGENTS.md § Security. Evidence: the input, the sink and the missing control. Never above 💡 without it.
- `other`: a defect that fits no token above and that the gate admits. Evidence: as strong as any other category asks, never a taste.

## The report

The report is the agent's whole answer, starting at column 0, and it is never committed. It is validated by `.claude/skills/oss-audit/check-report` (`python3 -I`, never `bash`).

```
# oss-audit report
Scope: <path>
Baseline: <command> — passed=<n> failed=<n>      | Baseline: not run — <reason>
Assumed load: <one line>
Triage: none|light|heavy
Shown: <n> of <total> findings
## Findings
<i>. <🔴|🟡|💡> <category> — <one line>
   File: <path>:<line>
   Evidence: <text>      | Hunch: <text>
   Differs: <text>       (optional)
## Considered and set aside
- <path>:<line> — <why>      | the single line: - none
Not checked: <text>
```

The rules:

- **Count.** `total` is the number of findings the gate admitted, before the cap. n = min(total, MAX_FINDINGS), numbered 1..n with no gap.
- **None.** `None.`, the single line under `## Findings`, appears exactly when total = 0, and requires `Triage: none`.
- **Triage none.** `Triage: none` requires total <= NONE_MAX_SUGGESTIONS and every finding 💡.
- **Fields.** Every field and every text is non-empty.
- **Finding lines.** Each finding has exactly one of Evidence or Hunch, then at most one Differs. Sub-lines are indented at least one space.
- **Citations.** Every `File:` and set-aside path is relative to the audited root and lies within `Scope:`. The file exists and the cited line is in range.
- **Set aside.** At most MAX_SET_ASIDE lines.
- **Layout.** Blank lines are ignored. Nothing follows `Not checked:`.
- **Severity.** A `Hunch:` finding is never above 💡, and 🔴 needs `Evidence:`.

The constants, each owned here once:

- MAX_FINDINGS = 20
- NONE_MAX_SUGGESTIONS = 3
- MAX_SET_ASIDE = 20

Triage values:

- `none`: total <= NONE_MAX_SUGGESTIONS and every finding a 💡.
- `light`: every admitted finding fits one delivery unit under `docs/lots.md` § Delivery units.
- `heavy`: anything larger.

The narrowed guarantee: the validator checks the `File:`, set-aside and expected citations, and scope membership. Citations inside `Evidence:`, `Hunch:` and `Differs:` prose are not checked mechanically.

check-report is this section's named mirror: a change here moves there in the same commit.

## Measures

Main runs these at the root and passes each output to the agent under the command that produced it. Before and after a refactor are measured with the same commands, reported with their command, and never set as a target.

- **Enumeration.** `git ls-files -- <scope>`, minus:
  - files `git check-attr` marks `linguist-generated` or `linguist-vendored`;
  - files whose first five lines hold `@generated` or `DO NOT EDIT`;
  - lockfiles (`*.lock`, `*-lock.json`, `*-lock.yaml`, `go.sum`).

  Each exclusion is counted in `Not checked:`. Ties are broken by path, ascending.
- **Churn.** CHURN_COMMITS = 200, and `git log -n <CHURN_COMMITS> --name-only --format=@%H -- <scope>`. The per-commit groups are kept, so co-change is counted per commit; the per-file count is derived from the groups.
- **Size.** `wc -l` over the enumerated files, and size times churn. Thresholds are in AGENTS.md § Conventions, referenced and never copied.
- **Touched files.** Only on a verification launch (`SKILL.md` § 0): `git diff --name-only <base>...HEAD`, with `<base>` the commit the refactor started from. Its output travels under `Measures:`, and the agent reads those files first.
- **Code index.** With the codegraph module selected and `.codegraph/` present, `codegraph explore` and `codegraph impact` over the top ranked files. Otherwise grep for the callers and importers of those files.
- **Read budget.** MAX_FILES_READ = 25:
  - it counts the audited code's files read whole, in scope or out;
  - the rule files (this module, AGENTS.md, docs, `.claude/agents/oss-reviewer.md`) do not count;
  - on exhaustion, the ranked files left unread go to `Not checked:` as partial coverage.
