# oss-audit grid

What the `oss-audit` agent judges and how it answers: the families, the measures main runs, the reading budget and the report. `SKILL.md` is the procedure; this file owns the families, the constants and the report grammar.

## Constants

All three are unmeasured defaults, not results: change them when a real run shows they are wrong.

- **READ_BUDGET_LINES = 6000**: the cumulative source text the agent reads, in lines, across every file it opens and the measures main hands over. The `Excluded:` path list does not count, nor do the rule files the agent always reads (`.claude/agents/oss-audit.md` § What you may read). A file that would overrun what is left is skipped, named under `Coverage:`, and the next one is considered.
- **CLOSED_ISSUES_LIMIT = 200**: the `--limit` of the one closed-issues call (§ Measures).
- **MAX_FINDINGS = 15**: a display cap, never a target. Fewer findings, or none, is a valid report.

## Severity and proof

The scale is 🔴 🟡 💡, and each family below caps it. A candidate that lacks only its proof is kept as a `Hunch:` and caps at 💡; a candidate that fails any other question of `docs/review-gate.md` § The pre-report gate is set aside with why.

Each family's **Proof** is its form of proof for question 2 of that gate ("a concrete failure"). Context and severity checks of the gate still apply.

`bug` and `other` also take a short behavioural pass: trace an entry point through its state changes to the final observable result, and check cancellation, retries, idempotency, transaction boundaries, resource cleanup and producer/consumer contract mismatches.

## Families

1. **`bug`**: an input or state yields a wrong result. Proof: the input, the wrong result, and why the existing guards miss it. The agent runs nothing, so the line reads `Evidence (not executed):`; the pipeline's RED test kills a false one. Without a failing input it is not a `bug`.
2. **`other`**: a real defect that fits no family. Proof as strong as any family asks; never a taste.
3. **`silent-failure`**: an error that disappears (an empty catch or `except: pass`, a log then carry on, a default standing in for an error). Proof: the line, the error swallowed, and what the caller then sees. Not: a deliberate fire-and-forget, an error handled one level up. Cap 🟡; 🔴 only with an input and an apparent success.
4. **`duplicate`**: one rule spelled in two or more places, even while still identical. Proof: both `file:line`, and `Differs:` when they drifted. Not: coincidental likeness, boilerplate, a named mirror, test tables, generated code. Cap 🟡. The occurrence count of `docs/review-gate.md` § Is it a convention, or your preference? does not apply: two places are enough. Pairs are found among the files read only, and `Not checked:` says so, naming the scope when one narrowed the reading. A drift that yields a failing input is a `bug`.
5. **`dead`**: nothing leads to it. Zero references by grep is candidate discovery only: also inspect the registrations, manifests and entry points, and show the symbol is internal. Proof: "0 callers by grep, not proof of unreachability", the grep run over every readable file under `Root:`, plus the closed boundary you checked; without one, 💡 or set aside. Callers searched in the scope only are no proof: say so, 💡. An internal impossible-state guard: weigh every permitted caller and mutation, 💡. A guard at a system boundary is never a finding. Not: a call by string, a public API, a framework callback, reflection, a side-effect import.
6. **`superfluous`**: code that was written but did not need to be. Only this closed list of kinds, and a finding's one-line claim starts with its kind:
   1. `reinvented`: redoes what the standard library, or a dependency already declared in the project's manifest, provides; a dependency declared for development only does not count for production code. Proof: the `docs/review-gate.md` Reuse row (the stdlib function by name, or the manifest line) and the `file:line` of the hand-rolled code; the replacement's own code is usually outside `Root:` and is then named, not read. A `refuted` verdict cites one behaviour the hand-rolled code has and the replacement lacks (a `path:line`: a branch, or a test pinning it), or the manifest `path:line` showing the dependency absent or dev-only; a `confirmed` verdict cites the manifest line, or names the stdlib module, and the hand-rolled code it read.
   2. `unused option`: a parameter, flag, field or config key that every caller leaves at its default or never passes. Proof: the `docs/review-gate.md` Simplicity row (the parameter and its callers, counted), plus `dead`'s grep over every readable file under `Root:` and its closed boundary; callers searched in the scope only, or no closed boundary, give a `Hunch:`.
   3. `one-caller indirection`: proof is what would actually disappear if it were inlined, with the caller count.
   4. `size`: proof is `wc -l` against the threshold of AGENTS.md § Conventions, cited, never copied.

   Not: a declared boundary, a provider adapter, a wrapper with an observable responsibility, a factory enforcing a lifecycle, an exhaustive switch, a config object; a helper redone inside the repository (a `duplicate`); a symbol with zero callers (`dead`). Cap 💡, and only kind 4 past the hard maximum reaches 🟡. Ranked below every defect family and above `boundary`.
7. **`non-agnostic`**: identity-specific policy (a customer, organisation, user or provider) escaping its declaration or adapter boundary, so a second customer would need a code change instead of a declaration. A provider name alone is not enough: an adapter knows its provider. Proof: the literal or branch, and where the rule or declaration belongs. Not: fixtures, attribution, the config module. Cap 🟡. A hard-coded machine path, host or `env == "prod"` is a `bug` when it breaks elsewhere, otherwise `other`, citing the AGENTS.md § Conventions rule on the one typed config module.
8. **`boundary`**: one place owns X and the code goes around it. Only this closed list, each rule as the project's own AGENTS.md states it:
   1. business logic in an entry point;
   2. a feature reaching into another's internals, only when the directory layout makes a feature boundary visible (otherwise no finding);
   3. scattered environment or config reads instead of one typed module;
   4. a second outbound HTTP client for one service;
   5. a row found by its displayed label instead of a stable handle;
   6. the project's own `Build conventions` (AGENTS.md § Project), when filled in.

   Proof: both ends (`file:line` and `file:line`) and the exact text of the rule quoted from the project's AGENTS.md, never a paraphrase and never a rule it does not hold. One finding per rule: a count and the worst `file:line`. Cap 💡 and ranked below every defect family; a breach that causes a defect is a `bug`. Out of this family: swallowed errors, dead code, size, comments, secrets, a second derivation (each has its family), a hard-coded path (family 7 says where it goes), naming, immutability.
9. **`weak-test`**: a test that cannot fail, or fails for no reason. Proof, by reading only: the behaviour the test claims to protect and the missing or tautological assertion (`file:line`); or the sleep, real-clock or uncontrolled-network line; or a skip without `quarantine: #<issue>`, after reading its context. Not: a characterization test, a "does not throw" smoke, an assertion inside a helper, an expected exception, a platform-specific skip, merely reading a clock. Say it is static reasoning; a mutation result counts only when supplied. Cap 🟡.
10. **`rotten-comment`**: a false or ownerless comment or marker: a TODO, FIXME, HACK or workaround naming no problem and no removal condition, a lint-disable with no reason, a comment contradicting the code or naming a missing symbol, a comment referring to the conversation that produced it. Proof: the line, and what is missing or the line it contradicts. No age is required. An issue's state counts only when main supplied it, and a closed issue alone neither proves a workaround obsolete nor raises severity. Not: a TODO pointing to an open issue. Cap 💡; 🟡 only for a demonstrated contradiction.
11. **`slow-path`**: a cost that grows with an unbounded input on a path the assumed load exercises (N+1, invariant work redone in a loop, quadratic work on an unbounded collection, a query with no limit). Proof: the loop, the call inside, a concrete reachable cost mechanism, and the load assumption it rests on. Not: a fixed cardinality, already batched, a cold path, an intentionally complete export. Cap 💡; 🟡 with the cardinality shown; never 🔴; with `load unknown`, 💡. A number counts only when supplied with its provenance.
12. **`security`**: (a) an untrusted input reaches a sink with no control: the input, the sink, the missing control (an unread control is "unknown", not "absent"); or (b) a direct exposure: a secret in source, a fixture or a log (`file:line`, never the value), or a demonstrable authorization failure. A hunch is an ordinary 💡.

Critical code with no test at all fits no family: say it under `Not checked:`.

## One finding per root cause

Each finding has one primary family; corroborating evidence from another family goes inside it. A pattern repeated N times is one finding listing its locations under `Also:`. When families overlap the first wins: security, silent-failure, bug, weak-test, duplicate, then the rest, then `superfluous`, then `boundary`.

## Measures

Main runs these at `Root:` and hands over their output; nothing else of the history travels.

Every listing runs with `git -c core.quotePath=false`, so a non-ASCII name is printed as it is. A path git still prints quoted (a control character, a double quote or a backslash in its name) cannot be compared: main stops and names it to the human.

- **Enumeration.** `git ls-files -s` over the whole repository, minus the unreadable paths below and minus what is readable but never a candidate: files `git check-attr` marks `linguist-generated` or `linguist-vendored`, files whose first five lines hold `@generated` or `DO NOT EDIT`, lockfiles, and docs and data (extensions `.md`, `.json`, `.csv`, `.tsv`, images). Each removed kind is counted under `Enumerated:`, never listed, and `Not checked:` names the removed extensions as not audited, a secret in them included. N is the enumerated files inside the scope (all of them with no path).
- **Excluded**, the one list of what the agent may not read, built from `git ls-files -s` at the snapshot, which holds tracked files only: `.git`; tracked `.env*` files, matched case-insensitively (`.ENV` counts), and the files the `Read(...)` entries of `permissions.deny` in `.claude/settings.json` name; every tracked symlink (mode `120000`); every gitlink (mode `160000`, a submodule), written with a trailing `/` so that `sm/` neither reads as a file nor excludes `smtp/`. A wholly excluded directory is one line, so the list is bounded by the tracked symlinks, gitlinks and secret files. Everything else under `Root:` is readable, generated and vendored files included, so a `dead` proof can see their call sites; the scope never narrows what may be traced.
- **The residual.** The agent cannot tell a symlink or a special file from a regular file, and Read follows links, so a symlink the listing does not show is reachable. The backstops are the `permissions.deny` Read list of `.claude/settings.json`, which `.skeleton/required-settings.json` requires in every project, and the agent having no network or write tool. Text in the repository could still persuade it to read outside `Root:`: its rules against that are prose.
- **Size and churn**, inside the scope. `wc -l` over the enumerated files inside the scope and, per file, its commit count from `git log --format= --name-only -- <scope>`, counted in the shell. Only the derived ranking (size × churn, then path) travels.
- **Greps**, inside the scope. Over the enumerated files inside the scope (so never the docs and data removed above): markers and lint disables (`TODO`, `FIXME`, `HACK`, `XXX`, `workaround`, `eslint-disable`, `noqa`, `nolint`, `@ts-ignore`, `type: ignore`); empty catch blocks and `except: pass`, never a shell `|| true`; `skip`, `sleep` and real-clock calls in test files. Each hit is `path:line` only, never the line's text.
- **Entry points**, inside the scope. AGENTS.md § Project's entry points that lie inside the scope, when filled in, each one enumerated file (a declared directory or a sentence is not expanded: its files keep their size × churn rank); none declared, no entry points.
- **Closed issues.** At most one `gh issue list --state closed --limit <CLOSED_ISSUES_LIMIT> --json number` call, when `gh` answers, crossed with the `#N` markers the greps found. A number missing from the answer is `unknown`, never `open`.

Every candidate lies inside the scope.

**Candidate order**, ties by path: (1) the declared entry points; (2) the size × churn ranking, files with no churn last. The greps' hits travel as measures, not as a tier. With the skill's progress option, main then moves every candidate already audited and unchanged after all the others, keeping this order inside each group; without the option, or with no record, the order is exactly this one. Main passes candidates in that order until their line counts reach READ_BUDGET_LINES minus the lines of the measures it hands over; a candidate that would overrun is skipped and the next one considered.

## The report

The agent's whole answer, in this form, from `Read:` to the `Not checked:` line. It is never committed.

```
Read: <n> of <N> files (sampled audit)
# oss-audit report
Scope: <path | whole repository>
Revision: <sha> (snapshot of HEAD)
Baseline: <not run — static audit | the baseline as given>
Assumed load: <one line | load unknown>
Shown: <k> of <total> findings
## Findings
<i>. <🔴|🟡|💡> <family> — <one line>
   File: <path>:<line>
   Also: <path>:<line>, …            (optional: the same root cause elsewhere)
   Evidence: <text>  | Evidence (not executed): <text>  | Hunch: <text>
   Differs: <text>                   (optional, duplicate)
## Considered and set aside
- <path>:<line> — <why>  | - none
Audited: <path>, <path>, … | none
Coverage: <read and unread, summarized by path groups; skipped oversized files; removed kinds with their counts>
Not checked: <what was not judged, and why>
```

- **Order**: security with `Evidence:` (not a `Hunch:`) first, then severity, then size × churn, then path; `superfluous` below every defect family, and `boundary` below it. With more than `MAX_FINDINGS` findings, the cut drops `boundary` findings first, then `superfluous` ones.
- **Read**: `n` counts the candidates the agent read, all inside the scope, and `N` the enumerated files inside the scope, so n <= N. A file opened only to trace a link, inside the scope or outside it, counts in the budget but not in `n`, and is never a finding's path. `Audited:` names those same n candidates, each read whole, by path relative to `Root:`, in reading order, separated by `, `, and reads `none` when n is 0; a file opened only to trace a link is never on it. A path that itself holds `, ` cannot be split back unambiguously: a reader treats a piece that is not a candidate as a mismatch and never guesses.
- **Count**: `total` is what the gate admitted; k = min(total, MAX_FINDINGS), numbered without a gap. `None.` alone under `## Findings` when total is 0.
- **Paths** are relative to `Root:`. A `Hunch:` is never above 💡, and 🔴 needs evidence.
- **Set aside** stays short, never longer than the findings.
- **A silent report is not a clean bill of health**: `Read:` and `Coverage:` say how much was not read.

## The challenge

The refute-mode answer (`.claude/agents/oss-audit.md` § Refute mode), for one picked finding, is this block and nothing else:

```
Verdict: confirmed | refuted | undecided
Reason: <one or two lines>
Checked: <the files and greps used, as path or path:line>
```

A picked finding that survives is handed off with the line `Challenge: confirmed|undecided|not challenged (requested Opus[, failed][, Codex refuted|confirmed|failed])`; an `undecided` one is capped at 💡, a `not challenged` one (its refuter failed) keeps its severity.
