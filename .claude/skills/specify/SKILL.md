---
name: specify
description: Turn a feature idea into a challenged, audited plan and then into GitHub issues — standalone issues by default, a shared seam first, and an epic with one issue per lot only where its lots cannot merge alone (or to group tasks over the per-step ceiling), each brief in the format Maestro accepts. Brainstorm with the human one question at a time, settle every open decision with them, have a planner agent write the plan in lots (AGENTS.md § Spec), have Codex challenge it, have a fresh auditor agent check nothing was forgotten, file the issues, audit them as filed, run the filing audit and repair what it refuses, and ask whether to label them `maestro:go`. Use when the user types /specify or asks to spec, plan, or break down a feature into issues or lots. Not for a change small enough to need no issue (AGENTS.md § Spec). Attended sessions only — it waits on the human, so an unattended run (Maestro, CI, `claude -p`) never starts it.
---

# Specify

**Unattended run:** never started there; with no human to answer, stop and say it needs an attended session.

From an idea to issues an agent can build. **Nothing is created on GitHub before step 7, and step 7 does not ask before creating**: every decision in the plan was already the human's at step 2, so filing it is the expected end of the run. The one thing the run asks at the end is whether to apply `maestro:go`, because that label spends model time on the body as it stands.

Read `AGENTS.md` first — § Spec (when an issue is owed, the task checklist, the lot rules) and § Plan challenge are the rules this skill applies, not restates; so are the lot brief (`docs/lots.md` § The lot brief) and the contract Maestro holds a brief to (`docs/agent-loop.md` § The contract a brief and a run are held to). Where they disagree with this file, they win.

**What a run guarantees, and what it never does.** The filing is refused before the first issue exists when two lots of one epic own a common file, which Maestro would refuse too, when a brief names a file or an `exists:` symbol neither the default branch nor another issue of the session has, or when a `### Blocked by` is not a real seam or closes a cycle (`.github/scripts/spec-audit --session`, over every issue of the run at once). Repairs are automatic only where the fix preserves the plan's meaning; anything else goes to the human in one batch. Every decision in the plan was already the human's while brainstorming, so filing needs no second sign-off; `maestro:go` does, because it spends model time on the body as it stands, and this skill never applies it unasked. `make spec-check` on the epic also runs the project's own `.skeleton/project-spec-check` on every lot body.

The skill belongs to no project: everything a project decides is read at run time (step 0) and passed to the agents inline.

## Who does what

| Step | Who | What |
| ---- | --- | ---- |
| 0 | main | Check the agents exist, read the run facts |
| 1 | main | Research, measure the real state |
| 2 | main, with the human | Brainstorm, the decision ledger, the questions block |
| 3 | `oss-spec-planner` | The plan in lots and every lot body |
| 4 | main runs Codex, then `oss-spec-planner` | Challenge, then fold what survives |
| 5 | `oss-spec-auditor` | One fresh pass: completeness, seams and ownership |
| 6 | main | Present the plan |
| 7 | main | File the issues |
| 8 | `oss-spec-filed-auditor` | One pass over the bodies as filed |
| 9 | main | The filing audit loop |
| 10 | main | The `maestro:go` question |

**Every spawn passes `subagent_type` and a prompt, and nothing else.** The model and the reasoning effort of an agent are the requested defaults in its own file, and an argument on the call would override them. They are requests, never proof: an environment variable or an organisation cap can override the frontmatter, so the completeness record names what was requested and says the effective model was not verified. **If a named agent type is unavailable, stop and tell the human to start a new session or run `/reload-skills`.** Never fall back to a general-purpose agent: that loses the request. The agents are read-only and hold no Bash; main runs every git and `gh` command and passes the results inline.

## 0. Preflight: the run facts

Run from a checkout of the default branch, current with `origin` (`git fetch`, then compare). **Before any read-only agent is launched, fetch `origin` and fast-forward the checkout it reads (`git fetch`, then `git merge --ff-only`, never a reset or a checkout that discards work); when it cannot fast-forward, stop and tell the human; and tell the agent the commit it read.** Gather, once, the facts every agent gets inline:

- **The write boundary**: `git show HEAD:.maestro.yml > <tmp>`, then `.github/agent-write-boundary --print <tmp>`, pasted in full.
- **From that config**: `epic.enabled`, `epic.max_lots`, `epic.allow_lone_lot`, `epic.integrator_paths`, `add_only_paths`, and `ui_paths` if set. `epic.max_lots` is a per-run batch size, not a limit on the plan; Maestro builds at most 50 lots per epic, and the filing audit refuses more.
- **Migration directories**: the lines of `.github/agent-migrations` (a directory, its number width and suffix, its checksum and append files). Comment lines only means none.
- **`AGENTS.md` § Project fields**: Stack, Build conventions, Cannot get wrong, E2E suite, Spec checker, Demo data, and the § Project docs table. A field still holding a `<…>` placeholder is **unset**: say what that costs (no spec path for how-to-test, no demo data, no way to know what the project's spec checker will refuse) rather than inventing one.

## The design bar

**The human wants the long-term product answer, not the quick one, even when it costs more work.** Every option you recommend in step 2 and every lot in step 3 is held to four tests, and a plan that fails one says so rather than hoping nobody asks:

- **Agnostic.** Nothing specific to one customer, one provider or one data source is compiled into the shape of the solution. If the first user is one customer, the second must need a declaration, not a code change; a provider sits behind the seam that already exists for it.
- **Reuses what exists.** Research names the module, component, route or table this builds on, and the plan says what it extends. A new abstraction beside an existing one that does most of the job is a defect; so is a copy of logic that has one owner today.
- **Scales.** Say what grows — users, rows, requests, tenants, lots — and how the design behaves at ten times today's figure.
- **Optimised where it counts.** Name the hot path and what it costs, measured rather than guessed where it can be (§ Conventions on measured claims).

**When the quick option and the durable one differ, recommend the durable one** and show in the ledger what the quick one would have cost later. The only exception is one the human makes explicitly, recorded as theirs.

## 1. Understand the ask

Restate the feature in two sentences and name what it is **for** (who reads it, what decision it changes). Then research it yourself — it is cheap and deterministic, and the agents never search the web or run commands: the code the feature touches, the doc that owns the area, prior issues and PRs (`gh issue list --search`, `gh pr list --search`), and closed epics touching the area (`gh issue list --label epic --state closed --search <area>`), because a default that reverses a contract another epic just landed needs an explicit ledger row. A question the code already answers is not a question for the human.

- **Measure the environment before writing a rule that repairs it.** A repair rule written for one kind of row fixed nothing when the real rows were another. Read the real state, read-only, and record the result in the ledger.
- **A figure in a seam carries the command that produced it** (§ Conventions), run read-only before filing and recorded in the brief.

**Keep the human's own words, and the source documents they point to.** Every message in which they asked for something or decided something is input to steps 3 to 8, verbatim — a paraphrase is where a requirement gets lost — and so is every source document they point to (a page, a brief, a spec), whole (a step-5 fold gets the line the auditor quotes). **Read each one to its end, following any continuation or next page, before planning.** A source document looks cut when it shows an unread continuation, a last heading with nothing under it, or a reference to a part of itself it does not hold; a reference to another document is no sign, and an excerpt the human gave as one is whole as given. Fetch one that looks cut again; if it still does, stop and tell the human, who supplies the rest or says where it ends; pass their answer with the document. A source document that cannot be fetched at all stops the run the same way. **A cut source stops the run wherever it is found**, by you, the planner or an auditor: no fold, no presentation and no filing until it is whole or the human has delimited it, and its missing part never becomes an open decision or a `## Questions` entry. When it clears, the run goes back to step 3 with the whole document: a fresh part 0, then step 4 and step 5 once each on the new plan, which is not a second pass of the old one.

## 2. Brainstorm and decide — with the human

**One question at a time**, through the question tool, each with 2–4 concrete options and **your recommendation first**, marked as such. Ask only what changes the plan: scope edges, behaviour on the unhappy path, what is refused, what ships now versus later, where a figure comes from. Never ask what a sensible default settles: take the default and list it in the ledger so it can still be overturned.

Keep a **decision ledger**, and show it back whenever it grows:

| # | Decision | Chosen | Rejected, and why |
| - | -------- | ------ | ----------------- |

A decision the human has not made yet stays **open**, and says who can close it. Open decisions are allowed in the final plan: each goes in the `## Questions` section of the issues that depend on it, which holds only those back from `maestro:go`, never the whole feature, and never as a `### Blocked by`. Stop brainstorming when every lot you can see has no open decision it depends on, or depends on one that is explicitly parked.

**A decision that belongs to someone outside the session** (the business owner, a customer) goes in a **Questions for <owner>** block: numbered, in their language, grouped as *to supply*, *to decide*, *defaults to validate* and *out of scope*, each copy-ready and standing alone.

## 3. Write the plan, in lots

**The context is bounded on purpose.** To keep each planner small, cut a feature into clusters of 3 to 5 tickets, up to 6 to 8 when they are linked. **One fresh planner per fold and per cluster, never a resumed one**: a resumed planner carries its whole earlier output and saturates. The planner has no write tool and the agents stay read-only (a test pins it), so it returns its plan in bounded parts, each under about 40 KB: part 0, the plan without bodies, with a cluster table and the one session manifest (every row, every `# title` line); then one part per cluster, bodies only. **Spawn part 0 first**, then one fresh planner per cluster of its cluster table, each given the step-3 inputs (the human's messages verbatim and the source documents whole, the ledger, the research, and the run facts with the Spec checker field, the migration lines and the Demo data), part 0 inline and the slugs it writes. The bodies come as fenced blocks, `manifest` (part 0 only) and `body:<slug>.md` (the planner's own example). An info string is `body:<slug>.md` with a slug of `[a-z0-9][a-z0-9-]*`, spec-audit's own slug grammar, and nothing else; anything else, such as `body:../x`, `body:a/b.md`, an uppercase or a leading `-`, is refused. **Main writes each fenced block verbatim to the file its info string names, and every later step reads those files, never a regex over a message.** A part's size is the whole text main received for it, measured with `wc -c` on that text saved as it came; an oversize cluster is re-spawned as two clusters and part 0 is re-folded by a fresh planner to update its table, while an oversize part 0 stops the run: tell the human to split the feature into two sessions. Main compares each part's info strings with that cluster's slugs: an extra or a missing slug refuses the part and re-spawns that cluster, and main never overwrites a file another cluster wrote. The cluster table lists lot and standalone slugs only; epic and decision bodies, and their titles, are main's, written before the session audit (`epic: <feature>`, `decision: <what is to be decided>`). The `manifest` and `body:<slug>.md` blocks are fenced with four backticks, so a body that holds a three-backtick block stays whole; the closing fence is at least as long as the opening one. **One fold rule, for steps 4 and 5:** a fold spawn is given part 0 and the objections or findings, never bodies; it re-folds part 0, then only the clusters whose bodies change are re-spawned, and a fold that adds or renames a slug re-spawns its cluster, since the audit reads a file per slug. Main passes part 0 inline (under about 40 KB); a path is not used because a read-only agent's Read of the scratchpad is unverified. The manifest keeps its four columns, so the title of each issue is its manifest comment line `# title <slug>: <title>`. Files go in the session scratchpad, never in the tree (§ Spec: plans are not committed).

Each spawn passes `subagent_type: "oss-spec-planner"` and the prompt above. Together the parts return the plan, every lot body in the template (the plain French recap, then the brief in English) and what it could not ground. The agent file holds the lot rules; this step does not restate them. Three things are yours to check on what comes back:

- **The waves are stated** — N lots in wave 1 of M, W waves — and each edge that remains is real. A single lot in wave 1 says what would have to be decided to widen it.
- **`## How to test` is optional unless the project requires it**: § Project's Spec checker field with `how-to-test: required` makes it, or a `No reader-visible change: <reason>` line, part of every lot that changes behaviour; pass the field to the planner and the auditors in the run facts.
- **Entry points** are `path:<symbol or section>`. The audit only warns when they are absent, so a missing one is yours to catch.
- **Integration is optional.** The files in `epic.integrator_paths` are never a lot's: a lot names the line it needs ("Integrator step: add <line> to <path>") and the integration step writes it after the wave. A plan either has an integration lot in the last wave, blocked by every lot it wires, or says what the integration owes: each registry line, each docs row, the `AGENTS.md` line. Maestro's integration may claim a path no lot owns, and after the last wave an unowned path is the epic's own (`docs/maestro.md`); a shared file that is not an integrator path still has exactly one owner lot.
- **An existing test that ranges over what the plan adds has an owner too, and so has one whose assertion or fixture must change with a literal or a behaviour a lot changes.** A test that loops over a registry, a list of parts, every binding or every node or edge of a tenant turns red when a lot adds one more, and whoever then edits it must own it: in an epic, Maestro attributes every path to one lot per run and refuses a path no lot owns while the waves run (unless the integration claims it; only after the last wave is it the epic's own), and a standalone issue is refused a file outside its own `### Owns`. Grep for those tests and put each in the `### Owns` of the lot whose addition turns it red, or list it as an integrator path, and grep the same way for the literal or the symbol a lot changes, giving each test whose assertion or fixture must change with it to that lot or to an integrator path; `### Reads` grants no write. A test that only has to stay green, unedited, needs no owner. The path audit reads declared paths only, so it cannot see one: this step is where it is found.

**A lot is agent-ready only if** the boundary's printed rules grant every file it owns, it lands a named test if it is a behaviour lot or a bug-fix lot (a mechanical or docs-only lot may omit `## Tests to land`, which Maestro does not require, unless it changes untested code, which owes a characterization test), and nothing it is blocked by is still open; anything else is human, and the plan says so. A migration lot is agent-ready only in a directory both granted by `write_paths` and listed in `add_only_paths`.

**Delivery units, standalone by default** (`docs/lots.md` § Delivery units). Use an epic only when merging any of its lots alone would leave the default branch invalid or behaviourally incomplete in a way that cannot be made inert, or to group independent tasks whose grouped standalone issue would exceed the per-step ceiling; a dependency or a preferred order alone gives standalone units. A shared seam ships first, as one standalone issue the units reading it are blocked by. A unit is not too small either: a unit carries at least about 45 estimated implement minutes (a project sets it in the `delivery` block of `.skeleton/project.json`; under it is the warning `unit-below-floor`, never a refusal), and **the fix is to group the session's smaller units in one area into one unit, their tasks listed together, never to re-estimate**; a shared seam other units are blocked by and an issue carrying `## Reproduction` are exempt. Nor too big: over the project's ceilings (default 1000 production lines or 90 implement minutes per step, 400 lines for a unit owning `.github/`, `terraform/`, `.githooks/`, `.claude/hooks/` or a migration directory) it is an epic or two units when the minutes overflow, two units when the lines do. An epic may group independent tasks only when the grouped standalone issue would exceed the per-step ceiling, as vertical slices of at least about 30 minutes, and it keeps the human `full-review`. Group by visible surface and by risk area, never fold in an issue with an open `## Questions`, and merge two units only when they change the same function or contract. Every change issue (an epic, a lot, a standalone issue; a decision issue none) carries `Expected size: ~<N> implement minutes, ~<M> production lines` outside the recap (`docs/lots.md` § Delivery units). A feature small enough to be one lot is one issue, not an epic (§ Spec), filed with the label `standalone`. Check on what comes back:

- **The units are drawn as one graph** for the whole session: each standalone issue and each epic, the real-seam edges between them, and the order they ship in.
- **The hot-file table**: every file three or more lot or standalone issues own (and do not create) is flagged, with a split suggested or the reason there is none. It is a warning, never a refusal, unless an epic's own lots overlap.
- **Each issue's tier line**, and each open question under `## Questions` of the issues it holds back.

## 4. Challenge the plan

With the codex module on — `python3 -I .skeleton/features selected` lists `codex`, and `AGENTS.md` § Codex is not the `Off in this project` stub; an off module's launcher stays on disk, so its presence proves nothing — `.claude/bin/codex-run challenge "<attack prompt + the full plan>"`, backgrounded, per § Plan challenge; without it, the plan says it was not challenged and the step ends here. Ask it to attack: wrong assumptions, a missed constraint, a seam two lots will read differently, a lot that is not independent, a simpler plan. Include "which edge between lots could be cut, and which lot could be split, to widen a wave?" and "where does this fail the design bar?".

The objections are claims. Spawn `oss-spec-planner` again (`subagent_type: "oss-spec-planner"`) under the fold rule of step 3, passing part 0, the objections and the run facts, with the source documents whole: it checks each against the code, folds what survives, and lists what it rejected and why. **You referee** — read what it rejected, and verify any rejection that matters.

## 5. Check nothing is forgotten — a fresh auditor

**The challenge attacks the design; this audits the coverage**, on the plan as it stands after step 4. A plan can survive every objection and still drop a requirement from the third message, an error path, or a file no lot owns.

Spawn `Agent` with `subagent_type: "oss-spec-auditor"`, **one spawn that runs both of its sections**, Completeness and Seams and ownership. Two sections of one pass see each other's findings (a guarantee that no lot owns is both), and two Opus passes at xhigh effort cost twice as much. Spawn two instances in one message, each told which single section to run, only when the plan has more than about ten lots, where one pass loses depth; that threshold is a judgement, not a measurement. Give it, inline and nothing else:

1. the human's messages verbatim, and each source document they point to, whole;
2. the ledger;
3. the full plan and every lot body;
4. the issues step 7 will create, with which are agent-ready, human or blocked, their delivery units and the hot-file table, and the open issues step 1 found already carrying part of the ask, each with the line that carries it;
5. the run facts of step 0;
6. the Codex objections already rejected and why, so it does not re-open them.

What comes back are **claims, not instructions**: verify each against the plan and the code. Fold what survives (a fresh `oss-spec-planner` spawn for a non-trivial fold). It follows the fold rule of step 3. A gap that needs a human decision goes into the ledger as **open**, shown at step 6, never settled by you. **One pass, not a loop.** Record the result in the plan under **`## Completeness check`**: each gap and whether it was folded, rejected (with why) or left open, each ask, decision or source requirement no issue of this run carries, with its exit (a non-goal, the default branch, an open issue) and its citation, the seam locations the auditor cited, and the requested model and effort of the agents that ran, as their files state them, with the line "effective model not mechanically verified". Step 9 refuses an epic body without that section.

## 6. Present the final plan

Show the human the plan, **the delivery units in the order they ship, and inside each epic the waves drawn out with the lots in each**, the hot-file table, the completeness check's result with each ask, decision or source requirement no issue of this run carries on its own line, with its exit and its citation, the Questions block if any, and the exact list of issues step 7 will create — titles, which are agent-ready, human or blocked and on what — then go straight on to step 7. A decision still open belongs in the ledger as **open**, never in a sign-off question.

## 7. File the issues

Every body goes through a file and `--body-file`, never an inline `--body`. **Every body — the epic, each lot, each decision issue — opens with the plain French recap of its profile, then carries its detail in English only, with no French block** (§ PR, pipeline step 9): a lot or a decision issue the four issue bullets (Pourquoi / Ce que ça fera / Comment on saura que c'est fait / À savoir), the epic the same four then `- **Lots** :` with one `  - #<n> — <plain sentence>` line per lot. Anything a human must act on, and any residual risk that matters, is also under « À savoir ». Write the files in the session scratchpad, never in the repo: plans are not committed (§ Spec).

1. **Pre-audit every body before the first `gh issue create`.** The recap: `python3 .github/scripts/recap.py --profile issue <standalone, lot and decision body files…>` and `python3 .github/scripts/recap.py --profile epic <epic body files…>`; fix every failure in the file and run it again until it exits 0, so nothing malformed is ever filed. **The session audit**: use the manifest of part 0 beside the bodies written from the clusters, one line per issue, `<slug> <epic|lot|standalone|decision> <epic slug or -> <body file>` (the grammar is the header of `.github/scripts/spec-audit`), and run `.github/scripts/spec-audit --ref <default-branch-head> --session <manifest>`: every issue of the run at once, so a Reads one issue creates for another resolves, every edge is checked as a real seam, and Owns overlap is refused inside an epic only. It prints the hot-file table and the order the units ship in. Main audits only part 0's session manifest, once every body is written, never a part alone, and takes each issue's title from its `# title` line. A refusal is a format, ownership or edge defect in a body: fix it with the planner's output, not by hand-waving.
2. **Labels**: `epic`, `lot`, `standalone` and `decision` exist (`gh label list --search`; `gh label create <name> --description "<what it marks>"` if missing), since `gh issue create --label` refuses an unknown label after the body is written.
3. **Data files land first.** Data that arrives as files from outside lands in a separate prerequisite PR, outside the epic and never a lot, at a path nothing reads yet; the human merges it before the lots that read it, so lots cite it from the default branch and can pass the audit.
4. **A decision issue per open decision whose owner is outside the session** (`decision: <what is to be decided>`, label `decision`, who closes it), filed first. An issue that would otherwise invent the value names it under `## Questions`, never under `### Blocked by`: Maestro reads free text there as an open decision and refuses the lot, and a decision is no dependency edge.
5. **The epic**: title `epic: <feature>`, label `epic`, body = the recap, the plan, the line `Expected minimum reviewer tier: Opus — <why>` (an epic describes the assembled diff), its `## Completeness check` and an empty `## Tasks` section. The recap's `Lots` bullet has no line yet: the lots have no number. `## Tasks` is its own level-2 section, since Maestro reads it at level 2 only. There is one. A `## Post-merge verification (<environment>)` section, owned by the human and run after the merge, carries any check that needs real customer data.
6. **One issue per standalone unit and per lot, in the order the session audit printed**, title from its `# title <slug>: <title>` line (`<type>(<area>): <goal>`), label `standalone` or `lot`. A blocker on an issue not yet created is a `LOT-<slug>` placeholder; once the issue exists, rewrite every placeholder and every id that carries its number to the real number with `.github/scripts/issue-edit`.
   **If any create or edit fails, stop**: file nothing more, and report what was filed (each slug and its number) and what was not; the human decides whether to finish or close what exists. A partial filing is never left for step 9 to discover.
7. **Fill the epic's checklist** with `issue-edit`: one `- [ ] #<n> <what merges> — agent-ready | human | blocked on <x>` line per lot, in wave order, and in the same edit one `  - #<n> — <plain sentence>` line per lot under the recap's `Lots` bullet; run `recap.py --profile epic` on the edited file before `issue-edit` sends it. **A task line names only its own lot**: a blocker goes in that lot's `### Blocked by`, never on its task line. A lot dropped from the plan is struck as `- [x] ~~<what>~~ not needed: <why>`, with no number.
8. **Link sub-issues** where the repository supports it: `.github/scripts/issue-edit --check <epic> <lot>` first, and link nothing while it refuses. If the call is refused, say so and rely on the checklist.
9. **Recheck the filed graph**: rewrite the manifest's slugs as the issue numbers, fetch every body as filed into the files it names, and run `spec-audit --ref <default-branch-head> --session --filed <manifest>`. A slug left unnumbered or a placeholder left in a body is `session-partial`.

**Every issue carries exactly one of `epic`, `lot`, `standalone` and `decision`**: an epic is `epic`, a lot of an epic is `lot`, a feature small enough to be one issue is `standalone`, and an open decision to settle is `decision`, so no issue is left unclassified. They are the only labels set unasked: Maestro reads `maestro:go` alone.

## 8. Audit the issues as filed

Fetch the bodies yourself (`gh issue view <n> --json body`, the epic and every lot) and spawn `Agent` with `subagent_type: "oss-spec-filed-auditor"`. Give it, inline: the human's messages verbatim and the source documents whole, the ledger, the plan's `## Completeness check`, the closed `decision` issues with their answers, and those bodies. It checks what the builders will read, since a requirement can still be lost writing a brief or its recap, and checks that the recap's « À savoir » carries every action and residual risk the English detail names. Claims, not instructions. A gap the plan already settled is fixed with `.github/scripts/issue-edit <n> --body-file`; a gap that needs a decision is never filled here, it goes to the human at step 10. One pass.

## 9. The filing audit loop

Run `make spec-check issue=<n> ref=<default-branch-head>` on each epic and each standalone issue the run filed, which reads the commit named, never your working tree. It prints one line per refusal, `spec-check: #<n>: <code>: <message>`, one per warning, `… warning <code>: <message>`, and exits 0 clean, 1 refused, 2 environment. Route **by code, never by message**; the table is the contract with `CODES` in `.github/agent-issue-brief`, and `specify.test.sh` holds the two equal.

| Code | Kind | Fix |
| ---- | ---- | --- |
| `owns-path-component` | mechanical | Remove the empty or `.` component |
| `owns-annotation` | mechanical | Strip the annotation; move the note to the goal |
| `owns-dir-slash` | mechanical | Add the trailing `/` |
| `owns-missing-creates` | mechanical | Add a Creates line only for an Owns path the plan already says is new (in the session audit, a path a declared `Blocked by` creates is accepted as is, but only when the body also lists it under `Reads`, since the edge is a seam by Reads alone; `spec-check` audits each issue alone); otherwise treat it as semantic (the path may be a typo or a missing lot) |
| `seam-directory` | mechanical | Name the file the seam means |
| `seam-not-listed` | mechanical | Add the seam's file to Reads |
| `seam-malformed` | mechanical | Rewrite to the plain form of its tag (`exists:` or `needs:`, the `needs:` target a whole `#<n>` or `LOT-<slug>` token); for a `needs:` line fix the line first, a `blocked-by-not-seam` reported beside it goes away with it |
| `seam-multiple` | mechanical | Give each claim its own line; a `needs:` word on a line that does not open with a tag is not counted, and under `--session` a `blocked-by-not-seam` reported beside a multi-claim needs line goes away with it |
| `tasks-unreadable` | mechanical | Reformat the item as a task line, only if no listed issue changes |
| `task-not-task` | mechanical | Drop the reference from the item, or reword it |
| `recap-missing` | mechanical | Write the recap of the body's profile from the plan, the English detail unchanged |
| `tier-malformed` | mechanical | Rewrite the line as `Expected minimum reviewer tier: <Sonnet or Opus> — <reason>`, keeping the plan's tier; an epic's is always Opus |
| `recap-malformed` | mechanical | Rewrite the recap to the grammar the message names (labels, order, separator, budget, no heading or backtick, a `Lots` line per lot), keeping its meaning |
| `no-owns` | semantic | Name what the lot owns |
| `owns-path-unsafe` | semantic | Replace the path |
| `owns-glob` | semantic | Own a file, or a directory ending in `/` |
| `owns-registry` | semantic | Move the file to the integration step; name the line |
| `owns-integrator-dir` | semantic | Same: it is the integrator's |
| `creates-not-owned` | semantic | Own the file, or drop the Creates |
| `reads-missing` | semantic | A lot must create it, or it lands first as data |
| `seam-path-unsafe` | semantic | Replace the seam's path |
| `seam-symbol-missing` | semantic | If another issue adds the symbol, write a `needs:` seam naming it and list that issue under `### Blocked by`; if a lot of the plan creates it, drop the tag and block the lot on that lot |
| `needs-without-blocked-by` | semantic | List the `needs:` target under `### Blocked by` (the edge is that entry), or drop the line |
| `needs-from-unknown` | semantic | Name the issue that owns the seam's path and adds the symbol, or give that issue the file in its Owns |
| `owns-overlap` | semantic | Combine the two lots, give the file to one of them, or promote them to separate delivery units; never order them with `### Blocked by` |
| `reads-needs-blocked-by` | semantic | Add the creating lot under `### Blocked by` |
| `migration-dir-foreign-file` | semantic | Read the message: a name the directory does not hold (wrong width, a test) is renamed to the configured pattern or moved to the package that reads the migration; a directory, or a parent of it, is replaced by the migration files themselves |
| `migration-dir-spelling` | semantic | Write the migration directory exactly as `.github/agent-migrations` spells it |
| `blocked-by-not-seam` | semantic | A question moves to `## Questions`; an issue whose Creates the body does not read leaves `### Blocked by` (it changes the order); otherwise the owned file is also listed under `### Reads` when the body owns a file its blocker creates, or a symbol the blocker adds to a file that exists is declared with a `needs:` seam |
| `session-dangling-ref` | semantic | Point the placeholder at the issue of the session it means, or drop it |
| `tier-missing` | mechanical | Add the plan's `Expected minimum reviewer tier` line for that issue; a plan that gives none is semantic |
| `size-missing` | mechanical | Add the plan's `Expected size: ~<N> implement minutes, ~<M> production lines` line for that issue; a plan that gives none is semantic |
| `size-malformed` | mechanical | Rewrite the line to the grammar, one line, positive figures |
| `session-partial` | human | The filing stopped part way: report what was filed and what was not, and let the human finish or close it |
| `blocked-by-cycle` | semantic | Merge the lots in the cycle, or cut the seam that makes one read what the other creates; a cycle that runs through an issue outside the audit (another epic's lot, a standalone issue) is cut on whichever side is not a real seam |
| `task-line-refs` | semantic | Drop the other issue from the task line; it goes under that lot's `### Blocked by` only when the lot reads what that issue creates (it changes the waves) |
| `task-not-sub-issue` | semantic | Link the sub-issue (after `issue-edit --check`), or drop the task: it changes which lots are built |
| `sub-issue-not-task` | semantic | Add its task line, or unlink it: it changes which lots are built |
| `epic-self-task` | semantic | Remove the item |
| `foreign-sub-issue` | semantic | Remove the sub-issue or move the lot |
| `epic-no-tasks` | human | The plan is missing; go back to step 7 |
| `epic-no-open-lots` | human | Close the epic, or file the lots still to build: the human's call |
| `epic-no-completeness` | human | Step 5 was not recorded; go back to it |
| `max-children` | human | Split the plan into epics |
| `boundary-refuses` | human | The lot is human, or `write_paths` must widen: the human's call |
| `project-check` | human | The project's own checker refused the lot body: show its message verbatim and ask the human; never reword the body to slip past it |

**Warnings never change the exit code**; list them for the human, with the proposed fix. `recap-legacy` is a body written before the recap format: accepted, never rewritten unasked. An open-lot overlap means another open issue owns the file too: it is information, the resync owns the resolution, and it never earns a `### Blocked by`. A free-text blocker on a human or blocked lot is a question in the wrong place: move it to `## Questions`. An open `## Questions` (`questions-open`) holds the issue back at step 10. Entry points missing or malformed: ask the planner.

**By kind:**

- **mechanical** — meaning-preserving. Apply with `.github/scripts/issue-edit <n> --body-file <file>`, then re-check. If the fix would change which issues are listed, who owns what, a `### Blocked by` or a lot's classification, it is not mechanical: treat it as semantic.
- **semantic** — changes ownership, blockers (so the waves), classification, scope or the issue set after the human saw the plan, so it is **never applied alone**. Batch every semantic refusal into **one proposal**: code → proposed edit → effect on the waves. One answer from the human approves it, adjusts it or refuses it. Apply the approved edits, then re-check.
- **human, or a code not in the table** — stop. Present the refusal verbatim, the issue, what was tried, the options with a recommendation.
- **environment** (exit 2) — retry once after a mechanical remedy (`git fetch`, installing PyYAML, re-reading the commit). If it persists, present it as an environment fault, never as a refusal of the plan.

**After the last round, recompute the session audit once more** (`--session --filed`, on the bodies as they now stand), before any `maestro:go` question: a repair can move ownership, a blocker or the issue set, and the hot-file table and the order must describe what is filed.

**Bounds.** At most 3 repair rounds, so at most 4 runs. Record each round's refusals as (code, issue, path) tuples, the path being the entry in the message, plus a diff of the bodies the round changed. A round counts as progress when it changed a body or a sub-issue link. The loop ends when a tuple survives its own fix, or when a round changed nothing at all: the refusal survived its fix, and goes to the human.

**An issue the run holds is never edited, and never worked around with a follow-up issue.** If `issue-edit` refuses because `maestro:go` is on the issue or its epic, the change is a cancel and relaunch (`docs/maestro.md`, the running ticket's steps), and only once the human approves it: `/maestro stop`, wait until the run is released, close its pull request unmerged if it opened one (a lot an epic's partial pull request leaves open, `Refs`: take `maestro:go` off the epic, let it merge, edit, relabel the epic), take `maestro:go` off, edit with `.github/scripts/issue-edit --relaunch <n>`, which refuses until the run is released and its pull request closed (and refuses `--add-label maestro:go`: the relabel is the human's), re-audit (step 9), then relabel on the human's go (step 10). Record the ledger change as a comment on the issue (`gh issue comment`); never relax the guard.

**If a check refuses what a doc recommends**, the doc is the defect: name the doc and the line in the residual report, and edit nothing owned from here.

**The report** lists every edit the loop made as issue → change, and every residual with its line, its issue, what was tried, why it stopped (cap, no progress, needs a decision, environment, unknown code) and the options.

## 10. The `maestro:go` question

Only on exit 0 from step 9 and its final session audit. **Ask per delivery unit, in the order the audit printed, and only for an eligible one**: no open `## Questions` (`questions-open`), and every unit it is blocked by already **merged**, not merely filed; a unit waiting on one is named with what it waits for, and asked about in a later session once that has shipped. For each eligible unit, list what `maestro:go` would build: on an epic, every agent-ready lot not blocked from outside it, in wave order, as one run; on a standalone issue, that issue alone. Name the units waiting and on what, the human lots, the warnings, and the changes the loop made. **Before asking, compare each eligible unit's body with the latest answers**: every `decision` issue closed since the body was last edited (`gh issue list --label decision --state closed --json number,title,closedAt`, the answer is in its closing comment or body; `gh issue view <n> --json updatedAt` bounds the body's last edit from above, a comment moves it too), the answers to the **Questions for <owner>** blocks, and the newest messages of the session. A body written before an answer is a body Maestro will build stale. An answer the body does not carry is folded in with `issue-edit` (an issue Maestro holds follows step 9's cancel and relaunch), re-audited (step 9, down to the final `--session --filed`), reported with the changes the loop made, and, when it changes scope or blockers, proposed to the human first as a semantic repair; never ask on a body you have not compared with the latest answers. Then ask through the question tool whether to apply `maestro:go` now on that unit. **Apply it only on an explicit yes, and never to an issue with no agent-ready lot to build.** If step 9 ended with a residual, there is no question: the residual goes to the human first.
