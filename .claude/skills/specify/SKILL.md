---
name: specify
description: Turn a feature idea into a challenged, audited plan and then into GitHub issues — one epic issue carrying the plan and its seams, and one issue per lot carrying that lot's brief in the format Maestro accepts. Brainstorm with the human one question at a time, settle every open decision with them, write the plan in lots (AGENTS.md § Spec), have Codex challenge it, have a fresh sub-agent check nothing was forgotten, then create the issues, have a second fresh sub-agent audit them as filed, and ask whether to label them `maestro:go`. Use when the user types /specify or asks to spec, plan, or break down a feature into issues or lots. Not for a change small enough to need no issue (AGENTS.md § Spec).
---

# Specify

From an idea to issues an agent can build, in seven steps. **Nothing is created on GitHub before step 7, and step 7 does not ask before creating**: every decision in the plan was already the human's at step 2, so filing it is the expected end of the run, not a new decision. The one thing step 7 asks is whether to apply `maestro:go`, because that label spends model time on the body as it stands.

Read `AGENTS.md` first — § Spec (when an issue is owed, the task checklist, the lot rules), § Autonomous agent (the brief Maestro accepts) and § Plan challenge are the rules this skill applies, not restates. Where they disagree with this file, they win.

## The design bar

**The human wants the long-term product answer, not the quick one, even when it costs more work.** Every option you recommend in step 2 and every lot in step 3 is held to four tests, and a plan that fails one says so rather than hoping nobody asks:

- **Agnostic.** Nothing specific to one customer, one provider or one data source is compiled into the shape of the solution. If the first user of a feature is one customer, the second must need a declaration, not a code change; a provider sits behind the seam that already exists for it.
- **Reuses what exists.** Step 1's research names the module, component, route or table this builds on, and the plan says what it extends. A new abstraction next to an existing one that does most of the job is a defect in the plan; so is a copy of logic that has one owner today.
- **Scales.** Say what grows — users, rows, requests, tenants, lots — and how the design behaves at ten times today's figure: the query, the payload, the bundle, the number of places a new case must be added. A design that needs one more hand-written branch per case does not scale, whatever it costs today.
- **Optimised where it counts.** Name the hot path and what it costs, measured rather than guessed where it can be (§ Conventions on measured claims); do not optimise what nothing reads often.

**When the quick option and the durable one differ, recommend the durable one** and show the difference in the ledger — what the quick one would have cost later, not just what the durable one costs now. The only exception is one the human makes explicitly, recorded in the ledger as theirs.

## 1. Understand the ask

Restate the feature in two sentences and name what it is **for** (who reads it, what decision it changes). Then research before asking anything, per § Research & reuse: the code the feature touches, the doc that owns the area, prior issues and PRs (`gh issue list --search`, `gh pr list --search`). Fan the search out to a Sonnet sub-agent when it spans more than a few files (§ Sub-agents). A question the code already answers is not a question for the human.

**Keep the human's own words.** Every message in which they asked for something or decided something is input to step 5, verbatim — a paraphrase is where a requirement gets lost.

## 2. Brainstorm and decide — with the human

**One question at a time**, through the question tool, each with 2–4 concrete options and **your recommendation first**, marked as such. Ask only what changes the plan: scope edges, behaviour on the unhappy path, what is refused, what ships now versus later, where a figure comes from. Never ask what a sensible default settles — take the default and list it in the ledger below so it can still be overturned.

Keep a **decision ledger** as you go, and show it back whenever it grows:

| # | Decision | Chosen | Rejected, and why |
| - | -------- | ------ | ----------------- |

A decision the human has not made yet stays **open**, and says who can close it. Open decisions are allowed in the final plan — they block only the lots that depend on them (step 3), never the whole feature.

Stop brainstorming when every lot you can see has no open decision it depends on, or depends on one that is explicitly parked.

## 3. Write the plan, in lots

**Cut for parallelism — it is the point of the plan, not a by-product.** A plan that reads as one sequence gets built as one sequence. Before settling the lots, look for the cut that puts the most of them in the first wave:

- **Split at a seam, not at a step.** Back-end route and the front-end that consumes it are two lots the day the payload is written into the plan: the front-end lot builds against a fixture of that payload, the back-end lot against a test asserting it. The same holds for a shared type, a pure function and its callers, a migration's schema and the code reading it.
- **Pull the shared piece forward, small.** When several lots need one new type or helper, make it a thin first lot (or put its exact signature in the seams so each lot can stub it) rather than letting the first lot that needs it grow into everyone's dependency.
- **Push the serial tail back.** Integration, docs and the `AGENTS.md` line go in the last wave, and should never be what holds a wave open — see **Integration is not a human lot** below for what integration is and who does it.
- **An edge between two lots must be real**: one lot reads a file another writes, or cannot run its tests without it. "It is easier to do after" is not an edge. **The one standing exception is the integration lot**: it is `Blocked by` every lot whose surface it wires, because it consumes what they build — a real dependency, and the only thing that puts it in the last wave, since Maestro builds waves from `### Blocked by` alone.

Then state the result plainly — **N lots in wave 1 of M total, W waves** — and say why each edge that remains cannot be cut. If wave 1 holds a single lot, say what would have to be decided to widen it.

The plan is what the epic issue will carry. It holds:

- **Goal** and **non-goals**, two or three lines each.
- **The decision ledger** from step 2, rejected alternatives included — the part a reader six months out cannot reconstruct.
- **Seams**, decided here and nowhere else: shared types and their fields, function signatures, file paths, API routes and payloads. A lot never invents a seam (§ Spec). **A seam on code that already exists says where**: its line opens, plain and once, with ``exists: `<symbol>` in `<path>` `` (no emphasis around the tag: `**exists:**` is refused), the path one file — never a directory — that the lot owns or reads, and step 7's audit refuses it unless the symbol is in that file at HEAD. A lot whose seam named a symbol the seed file lacked stopped mid-build and lost the run; a seam a lot of this plan creates is not tagged `exists:`.
- **Lots.** Per lot: a slug, the goal, the files it **owns** (exclusively — no two lots own one file; a literal file path or a directory, the grammar `.github/agent-issue-brief` accepts), the files it may read, the files it **creates** (each one also in its owns), its **entry points** as `file:function` — where the builder starts and which functions change — the seams it honours, the tests it lands, and `Blocked by` (other lots, or an open decision). Apply every lot rule in § Spec: not too small, registry files and migrations stay the integrator's, no lot whose brief costs more than its work. **A lot whose owns span three or more layers** — packages, or top-level directories — **is split at a layer boundary**, unless it cannot be divided, and the plan says why: on one run, a lot spanning a seed, its domain, its store and its alerts spent 38 of about 40 minutes rebuilding that chain by exploring the code (55 turns), because its brief named the files and not where to start. **Owns lists every file the lot will modify**, the one where it "only" mounts a component or adds an import included, and **a view or page has one owner lot**: a lot never edits a file another lot owns, since Maestro refuses a patch path owned by a lot that is still due but not built in the same run, and attributes a path two built lots own to neither. A second lot needing a change in that file is `Blocked by` its owner and names the change for it, or the two are one lot.
- **Who can build each lot.** A lot is **agent-ready** only if every file it owns matches a `write_paths` glob of `.maestro.yml`, no `deny_paths` entry, and nothing in the boundary's built-in deny core — check it with `printf '%s\0' <owned paths…> | .github/agent-write-boundary .maestro.yml` — it lands at least one named test, and nothing it is blocked by is still open. A manifest such as `package.json` is out for a different reason — never granted. A migration lot is agent-ready only when its directory is granted by `write_paths` **and** covered by `.maestro.yml`'s `add_only_paths`; otherwise the migration stays the integrator's (§ Spec, on migrations). Such a lot adds only migrations, their checksum lines and the list line there: `.github/agent-migration-check` refuses any other file in a listed directory, a test included, so the lot proves its migration from a test in the package that reads it. Anything else is a **human** lot, and the plan says so plainly — the `AGENTS.md` line of a feature is always one, and so is every operational step the release owes (a seed run, an apply), which Maestro writes at no point.
- **Integration is not a human lot.** In an epic run the integrator **is** Maestro's integration step (`docs/maestro.md`). The files `.maestro.yml`'s `epic.integrator_paths` lists — the registry files of § Spec — are never a lot's: a builder names the line it needs and the integration step writes it after the wave, so they appear in no lot's Owns. What remains of integration — the feature's entry in the navigation, its docs page, its rows in the project's index docs — is one **agent-ready integration lot in the last wave**, `Blocked by` every lot whose surface it wires, built in the same run. It stays a lot rather than a free hand for the integration step because, before the last wave is integrated, Maestro refuses a patch path that no built lot owns, no integrator path lists and the integration step has not claimed; only after the last wave is a path no lot owns the epic's own, which the final integration may write (`docs/maestro.md`). This repo's rule is that a shared file like these still gets exactly one owner lot, so it is reviewed against a brief. Its brief names the registry lines the integration step must add, so they are reviewed against something written down, and it lands its own test like any lot.
- **A bug fix carries its reproduction.** A lot that fixes a defect gets a `## Reproduction` section — the steps and the observed versus expected result — and Maestro then owes a failing-test run before the fix. It goes in that lot's issue, never on the epic's body, which Maestro refuses. `maestro:go` is the only label; the commit type is the implementer's to declare.
- **Waves**: the lots in dependency order, the ones in one wave having no edge between them.

Size the checklist by § Spec: a feature small enough to be one lot is one issue, not an epic.

## 4. Challenge the plan

`.claude/bin/codex-run challenge "<attack prompt + the full plan>"`, backgrounded, per § Plan challenge — ask it to attack: wrong assumptions, a missed constraint, a seam two lots will read differently, a lot that is not independent, a simpler plan. Include **"which edge between lots could be cut, and which lot could be split, to widen a wave?"** and **"where does this fail the design bar — customer- or provider-specific shape, a reinvented piece that already exists, a branch per case, a hot path nobody measured?"** in the prompt. Verify each objection against the code. Fold in what survives, and **list what you rejected and why in the plan itself**. If the human asked for it, add an Opus sub-agent challenge in parallel.

## 5. Check nothing is forgotten — a fresh sub-agent

**The challenge attacks the design; this step audits the coverage**, on the plan as it stands after step 4's objections are folded in. They are different questions: a plan can survive every objection and still drop a requirement the human stated in the third message, an error path nobody discussed, or the file no lot owns.

**A sub-agent, not you.** You wrote the plan, so you read what you meant; a fresh reader has only what is written, which is exactly what the builders will have. Give it no conversation, only five inputs, inline in the prompt. It is read-only and cannot run the boundary itself, so you produce the fifth:

1. the human's own messages from step 1, verbatim;
2. the decision ledger;
3. the full plan;
4. the list of issues step 7 will create, with which are agent-ready, human or blocked;
5. the boundary's printed rules, from HEAD's config: `git show HEAD:.maestro.yml > <tmp>` then `.github/agent-write-boundary --print <tmp>`, pasted in full.

Spawn it read-only at the spec tier of § Sub-agents (`Agent` with `subagent_type: "Plan"`), and make it work through this list, quoting for each gap the line of input it comes from and saying where the fix belongs:

- **Every ask and every decision lands somewhere.** Each thing the human asked for or decided maps to a lot, a seam or a stated non-goal. List each one with where it went; an orphan is a gap.
- **Every file has one owner.** Each file the plan changes — a page a lot only mounts something in included — is owned by exactly one lot or is listed in `.maestro.yml`'s `epic.integrator_paths` — registry files, migrations, config, docs, the integration lot's files and the `AGENTS.md` line included; the integration lot is `Blocked by` every lot it wires.
- **Every edge is real, and every wave as wide as it can be.** For each `Blocked by` between two lots, name what the later lot reads that the earlier one writes — a file, a type, a route, a migration — or the test it cannot run without it. An edge with no such answer is cuttable: say so, and say which seam (a fixture of the payload, a stubbed signature) would cut it. The integration lot's edges are the standing exception. Then say whether any lot of a later wave could move to an earlier one once its cuttable edges are cut.
- **Every seam is complete.** A type, payload or signature that two lots share is in the seams with its fields; nothing one lot needs from another is left for the lot to invent.
- **Every seam is located.** For each seam, cite the `file:line` where its symbol is defined today, or write `NOT FOUND`. A `NOT FOUND` seam must be one a lot of this plan creates — that lot owns and creates the file, and every lot using the seam is `Blocked by` it; otherwise it is a gap. An `exists:` seam answered `NOT FOUND` is always a gap.
- **Every lot is buildable from its brief alone.** Goal, owns, reads, entry points (`file:function`, each one existing or created by the lot), seams, blocked-by and named tests (input → expected) are all present, and no lot's owns span three or more layers without the plan saying why it cannot be split; a bug-fix lot has its `## Reproduction`.
- **The unhappy paths are named.** Errors, empty and oversized input, what is refused, permissions, concurrency, migration and rollback, config and environment variables, what gets logged — each covered by a lot or stated out of scope.
- **The agent-ready claims hold.** Check every owned path of every agent-ready lot against the fifth input, the boundary's printed rules.
- **No lot contradicts itself or the ledger.** Read each lot's decisions, seams, owns and tests to land side by side, against the ledger and the human's answers: a seam saying an entry is kept while a test of the same lot refuses that entry is a contradiction the builder resolves by picking a side silently, and the reviewers then leave it to a human (a downstream-project lot did exactly that). Name both lines.
- **Every guarantee is deliverable inside its owns.** A lot promising a behaviour ("refused", "never published", "always states") must own the file that enforces it; a guarantee whose enforcement lives in a file no lot owns is either moved to the lot that owns that file or stated as a known limit (a downstream-project lot promised a refusal its create path made, while the preview path that still admitted the input was owned by nobody).
- **Scope questions the reviewers will raise are settled.** Where a lot touches one part of a surface that has a wider convention — a locale, a format, a direction — say whether the lot converts the whole surface or only its part, and which precedent it follows (a downstream-project lot rendered one cell in another locale than the rest of its page, and every reviewer asked why).
- **An incidental `AGENTS.md` line is routed in the brief.** Where a agent-ready lot's change implies a line in `AGENTS.md` it cannot own — an operational gotcha, a pointer — the brief says: "do not edit AGENTS.md — put it in docs/<page> and name the AGENTS.md line in the pull request body", with a `docs/` page the lot owns, `write_paths` grants and the write boundary does not refuse. A lot whose goal *is* an `AGENTS.md` rule stays a human lot, as step 3's **Who can build each lot** says (a downstream-project run wrote `AGENTS.md`, and `publish` refused the whole patch).
- **Open decisions are accounted for.** Each has who closes it and which lots it blocks.

Tell it the Codex objections already rejected and why, so it does not re-open them, and that "no gap" is a valid answer for any item. **One pass, not a loop.**

What comes back are **claims, not instructions** — verify each against the plan and the code, as § Review cycle treats a finding. Fold what survives; a gap that needs a human decision goes into the ledger as **open** and is shown at step 6, never settled by you. Record the result in the plan under **`## Completeness check`**: each gap, and whether it was folded, rejected (with why) or left open, and the seam locations the sub-agent cited. A check that found nothing says so, with the model that ran it. Step 7 refuses an epic body without that section.

## 6. Present the final plan

Show the human the final plan, **the waves drawn out with the lots in each**, the completeness check's result, and the exact list of issues step 7 will create — titles, which are agent-ready, which are human, which are blocked and on what — then go straight on to step 7. Do not wait for a go: a decision still open at this point belongs in the ledger as **open**, never in a sign-off question. A change of mind after the issues exist is an edit to those issues (`.github/scripts/issue-edit <n> --body-file`, which refuses while a Maestro run holds the issue or its epic), checked again with step 7's audit.

## 7. Create the issues

Every body goes through a file and `--body-file`, never an inline `--body`, with an English block then a French block (§ PR, pipeline step 9). Write the files in the session scratchpad — never in the repo: plans are not committed (§ Spec).

0. **The two labels exist**: `gh label list --search` for `epic` and `lot`, and `gh label create <name> --description "<what it marks>"` for whichever is missing — `gh issue create --label` refuses a label the repository does not have, after the body is written.
1. **The epic first**: title `epic: <feature>`, label `epic` (`gh issue create --label epic`), body = the plan from step 3, its `## Completeness check` from step 5 and an empty `## Tasks` checklist. Note its number. `## Completeness check` is a level-2 section like `## Tasks`, English then French inside it. **`## Tasks` is its own level-2 section, between the English block and the French one — never nested inside a language block**, where it would sit under that block's heading and Maestro, which reads `## Tasks` at level 2 only, would find no task line and skip every lot as not listed in the epic (seen on a downstream-project run). There is one `## Tasks`, not one per language.
2. **One issue per lot**, in wave order, title `<type>(<area>): <lot goal>`, label `lot` (`--label lot`), body:

   ```markdown
   ## 🇬🇧 English

   Part of #<epic>. <goal, two or three lines>

   ### Owns
   - <path/to/file.ext>
   - <path/to/dir/>

   ### Reads
   - <path>

   ### Entry points
   - <path/to/file.ext>:<function> — <starts here | changes>

   ### Creates             (files this lot brings into existence, each also under Owns)
   - <path/to/new-file.ext>

   ### Seams
   - exists: `<symbol>` in `<path/to/file.ext>` — <the seam, quoted from the epic>
   - <a seam this plan creates, quoted from the epic>

   ### Blocked by
   - #<lot> | <open decision> | none

   ## Reproduction        (a bug-fix lot only)
   - <steps> → observed <x>, expected <y>

   ## Tests to land
   - <named case: input → expected>

   ## 🇫🇷 Français

   <the same brief, in French>
   ```

   **`### Owns` has a grammar, and Maestro refuses a lot that breaks it:** each entry is one literal file path, or a directory ending in `/`, and nothing else on the line — no annotation, no whitespace, no glob, no registry file. `- src/x/view.tsx (one insertion)` or `- src/api/handlers/ (handler + tests)` refuses the lot; the note belongs in the goal.

   `## Tests to land` must be a level-2 heading with at least one line under it, before the next level-2 heading: that is the section Maestro refuses an issue without. `### ` sub-headings above it are fine. `## Reproduction` is spelled exactly so, once — a near miss or a duplicate is refused before any spend.
3. **Fill the epic's checklist** with `.github/scripts/issue-edit <epic> --body-file`: one `- [ ] #<n> <what merges> — agent-ready | human | blocked on <x>` line per lot issue, in wave order. It is the § Spec task checklist — each line is a PR that merges on its own, ticked when it merges — not a list of lots: here a lot and a task coincide only because each lot issue ships as its own PR.
   **A task line names only this epic's own lot issues.** Maestro takes the first number of a `## Tasks` line as the lot and reads the rest as a status hint, and this repo's epic-closing reader (`listed_refs`) takes every reference on the line as one of the epic's lots, so a blocker in another epic (`#77`) goes in that lot's `### Blocked by`, never on its task line.
4. **Audit every body before the first lot issue is created** — a format slip caught here costs a re-edit; caught by Maestro it costs a refused run. The lot bodies go through `.github/scripts/spec-audit`, from a checkout whose HEAD is the default branch as Maestro will build it:

   ```bash
   .github/scripts/spec-audit <lot body files…>      # every lot at once: Reads may point at another lot's Creates
   ```

   It exits 0 or prints one line per refusal. It refuses an `### Owns` entry outside Maestro's grammar or absent from HEAD and from the lot's `### Creates`, a `### Creates` entry not under the lot's Owns, a `### Reads` entry absent from HEAD that no lot creates, two lots owning a common file, and an `exists:` seam whose path is not one of the lot's own Owns or Reads files or whose symbol is not in that file at HEAD (`git grep -w`). It reads HEAD, never the working tree: a file only on your disk does not exist for a builder. Then the epic, with this repo's parser of the brief format (`.github/agent-issue-brief`, which mirrors Maestro's readings) loaded as a module:

   ```python
   import importlib.machinery, importlib.util
   loader = importlib.machinery.SourceFileLoader("issue_brief", ".github/agent-issue-brief")
   spec = importlib.util.spec_from_loader("issue_brief", loader)
   pe = importlib.util.module_from_spec(spec); loader.exec_module(pe)

   assert pe.has_content(pe.section(epic_body, "Completeness check", 2)), "no ## Completeness check"
   assert set(pe.task_hints(epic_body)) == set(lot_numbers)   # every lot, from the epic's ## Tasks
   if hasattr(pe, "listed_refs"):              # the epic-closing reader, where this repo has it
       refs, unreadable = pe.listed_refs(epic_body, "<owner>/<repo>")
       assert unreadable is None, unreadable
   ```

   Then the write boundary, per lot, on the paths it owns, against HEAD's config, never the working tree's: `git show HEAD:.maestro.yml > <tmp>`, then `printf '%s\0' <owned paths…> | .github/agent-write-boundary <tmp>` — exit 1 names each refused path and why; exit 2 is the environment, not a refusal.

   The completeness assertion runs before the epic is created, the task assertions after its checklist is filled. Any failure goes back to step 7's body, never to the audit or the parser. An issue already filed — written or edited by hand outside this skill, or edited after filing — goes through the same audit before it is labelled, with `make spec-check issue=<n>` (`.github/scripts/spec-check`) from a checkout of the default branch: on an epic it fetches every lot and runs spec-audit on them, checks `## Completeness check` and each `## Tasks` line, and passes every lot's owned paths through `.github/agent-write-boundary`, against HEAD's `.maestro.yml` as step 7.4 does; on any other issue it audits that issue alone. It is read-only, and exits 0 only when nothing is refused. Exit 0 only means Maestro will not refuse the paths; whether the lot is agent-ready is still step 3's **Who can build each lot** (a migration can pass the boundary and still be the integrator's).
5. **Link them as sub-issues** where the repository supports it: `gh api repos/{owner}/{repo}/issues/<epic>/sub_issues -F sub_issue_id=<lot issue's numeric id>` (the `id` from `gh api repos/{owner}/{repo}/issues/<n>`, not its number). Run `.github/scripts/issue-edit --check <epic> <lot>` first and link nothing while it refuses. If the call is refused, say so and rely on the checklist.
6. **Audit the issues as filed — a fresh sub-agent on Sonnet.** Step 5 audited the plan; this audits what the builders will actually read, since a requirement can still be lost writing a lot's brief or its French block. Fetch the bodies yourself (`gh issue view <n> --json body`, the epic and every lot) and spawn `Agent` with `subagent_type: "Plan"` (built in and read-only, as step 5's) and `model: "sonnet"` — a cost choice, as for step 1's fan-out, not a claim that the check needs less. Give it, inline and nothing else: the human's messages from step 1 verbatim, the decision ledger, and those bodies. It lists each ask and decision with the issue and line that carries it, and anything no issue carries, or that a lot's English and French blocks state differently. It also re-runs step 5's contradiction, guarantee, scope and `AGENTS.md`-routing checks on the bodies as filed — a contradiction inside one lot body, a guarantee enforced outside its owns, an unsettled scope question, an incidental `AGENTS.md` change with no routing sentence — since a brief can gain any of them in the writing. Claims, not instructions: verify each. A gap the plan already settled is fixed with `.github/scripts/issue-edit <n> --body-file`, then step 4's audit re-run on every lot body and the epic's. A gap that needs a decision is never filled here: it goes into the listing below, beside the `maestro:go` question, for the human. One pass, and the listing says what it found, or that it found nothing.

**`epic` and `lot` are the only labels set unasked**: they classify the issue and nothing reads them — Maestro reads `maestro:go` alone (`.maestro.yml`). A feature small enough to be one issue gets neither.

**Ask before labelling with `maestro:go`, never apply it unasked.** `maestro:go` is the human's authorisation of a body as it stands — Maestro snapshots it at label time — so the skill that wrote the body never applies it on its own judgement. End by listing what `maestro:go` would build: on the epic, every agent-ready lot not blocked from outside it, in wave order, as one run; on a single lot issue, that lot alone. Name the lots waiting and on what, and the human lots. Then ask, through the question tool, whether to apply `maestro:go` now — on the epic, or on which lot issue. Apply it only on an explicit yes, and never to an issue with no agent-ready lot to build.
