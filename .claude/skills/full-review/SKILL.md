---
name: full-review
description: Two independent reviews of the same diff — the project's Claude reviewer (oss-reviewer at the tier AGENTS.md § Reviewer tiers gives, else a general-purpose Opus agent), and the Codex built-in reviewer — then each side's findings handed to the other model to refute, the survivors verified against the real code, fixed, and pushed to the PR. One pass, with a second cycle only when AGENTS.md § Review cycle owes one. Standing for anything built in lots — once per lot at the lot's tier, once on the assembled diff on Opus. Otherwise use when the user explicitly asked for a full, double, adversarial, or Opus+Codex review, when the diff is on a run row of the threshold in this skill's § The threshold (a size row only offers it), or when your own judgement says the change warrants it — a key feature, a critical debug, a failure that would be expensive to find later. Not the default review for a small change. Attended sessions only unless asked — an unattended run under Maestro never starts it.
---

# Full review

**Unattended run:** a Maestro run does not start it (its own review stands in; the human-driven pass runs only when a human merges, `AGENTS.md` § Before a bot pull request merges); a human or CI job that asks for it explicitly is Door 1 and may run it.

Two reviewers on one diff, each one's findings handed to the other to refute, and you referee what is left. **The review is not finished until the surviving fixes are committed and pushed to the PR** — §8, and the step a long run drops, because by then the interesting work feels done.

**One pass by default** — the rigour comes from the cross-challenge in §4, not from repeating the review. Whether a second cycle is owed is read off what the fixes changed, by the rule `AGENTS.md` § Review cycle owns (§7).

**Gated by the doors below, for cost — not for permission.** Codex runs freely elsewhere (`AGENTS.md` § Codex); this skill is expensive, spending two full reviews plus a challenge pass on every finding.

**A change built in lots comes through no door at all.** `AGENTS.md` § Review cycle makes this skill the standing shape there — one scoped run per lot before it merges, then one on the assembled diff — so the doors below apply to a change that was *not* built in lots.

For that change, an agent may invoke it through **three doors** (`AGENTS.md` § full-review states the rule; the threshold below is its detail):

1. **The user asked** — `/full-review`, or "give this a full review", "double review this", "have Codex and Opus both look at it" in their own words.
2. **The diff is on a run row of the threshold below** — a standing authorisation, so no per-change permission is needed. A size row only **offers** one.
3. **Your judgement** — a key feature, a critical debug, a change whose failure would be expensive to discover later. No authorisation needed here either.

**The project may narrow the doors**: § Project's `Full-review doors` field, read first, says how, and where it speaks it overrides the three doors as `AGENTS.md` words them. Its clauses are separated by `;` and their items by `,`. `no door 3` closes door 3, the agent's own judgement. `offer: <rows>` makes the threshold rows it names offer a review instead of running one; `run: <rows or paths>` makes a row run. Rows are named by their words, case-insensitively and without the leading article: `size rows` is the two size rows, `new module or public interface` is the row of that name, and the `Cannot get wrong` row by its name. A path or description that `run:` lists and that is no row of the table below is an extra run row: extra rows add to the table, they never replace a row. A row named under both `offer:` and `run:` is treated as an offer, and the report says the field contradicts itself. The rows the field turns into offers are offers for a bot pull request too (`AGENTS.md` § Before a bot pull request merges). `bot review: cross-family` is the project's statement that its bot's own pre-publish review runs a second model family beside the first and settles each finding against the code: a bot pull request on a threshold row then needs no human-driven full review (`AGENTS.md` § Before a bot pull request merges). It never spares an epic's assembled diff, and it does not apply to a pull request whose run reports a single-family review (the second family was out): the human review runs then. The skeleton does not read the bot's configuration to check the claim: the project makes it, the bare clause is enough (no confirmer slot; the project may note who accepted it beside the field), and an absent clause means the human review runs. Door 1 is never closable: the user asking is always enough. A field that is absent, `default`, or says nothing about a door leaves the three doors as written here.

**Open the report by naming the door, and for door three name the reason in one line.** A discretion that has to state its ground stays auditable and can be overruled next time; a silent one is a blank cheque, and the two full reviews land on the human's budget either way.

### The threshold

Read it off `git diff --stat main...HEAD` rather than off how much work the change felt like — a number you can check beats a feeling you cannot. Any one run row is enough to run it, any one size row to offer it; a project tunes the defaults through the field above.

| Trigger | Default |
| ------- | ------- |
| Production source files changed | ≥ 5 (offer) |
| Lines changed in production source | ≥ 200 (offer) |
| A new module, subsystem, or public interface | any (**run**) |
| A change under `.github/`, `terraform/`, `.githooks/`, `.claude/hooks/`, or a migration directory `.github/agent-migrations` lists | any (**run**) |
| The paths `AGENTS.md` § Project lists under "Cannot get wrong" | any (**run**) |

A **run** row opens the door: run this skill and say which row opened it. An **offer** row is size alone, where an automatic dual review cost more wall-clock than it found (the oss-skeleton decision history, OSS-Ventures/oss-skeleton docs/decisions.md): say in one sentence that a full review is available, then carry on with the ordinary cycle without waiting for an answer. Tests, fixtures and docs do not count toward the counts: a large test file is not a large risk, and counting it would make the threshold trip on exactly the diffs `AGENTS.md` § Review cycle says to stop reviewing.

**Which tier the Claude side runs at is a separate question from whether this skill runs at all** — `AGENTS.md` § Reviewer tiers answers the first where that section is on (else `oss-reviewer` runs at the model its file pins), the doors the second. A full review at Sonnet is still two reviewers and a cross-challenge, which is the whole of what a door buys.

Below every run row the ordinary review cycle (pipeline step 4) is the default, but door three is open: a small diff in the wrong place is exactly what it is for, as long as the report names it ("full review, door three — this is the auth path").

**A Codex agent runs this procedure too**, through `.agents/skills/full-review/SKILL.md`: the same doors and threshold, with `codex-run review` and `ask` as the only calls and no sub-agent.

Read the project's conventions from `AGENTS.md` — this repo's single source of truth. Where this says "the gate", read the gate table in `docs/pipeline.md` § Gate (`npm test`, `make all`, `cargo test`, `pytest`, whatever the repo actually runs). If there is no gate, say so plainly rather than inventing one: an unrun gate reported as green is among the failures this skill exists to prevent.

## 1. Scope the diff

```bash
git branch --show-current
git diff --stat main...HEAD
git status --short
```

Pick the Codex scope from the tree: dirty → `--uncommitted`, clean → `--base main`. Both reviewers must see the same set of files, so state that set explicitly in the Claude reviewer's prompt.

If the tree carries modified files unrelated to the branch's work, list them separately and say they are out of scope — a finding against pre-existing work attributed to this branch wastes a fix cycle.

**Scoping a lot run.** A lot is reviewed in its own worktree, against its own base, and the caller has both. Run every command from inside the worktree and pass the absolute path *and* the base to the Claude reviewer: a linked worktree shares the repo's refs, so `main...HEAD` inside one spans every wave already merged, and a sub-agent resolves every path against the main repo until the worktree path anchors it.

```bash
cd <absolute worktree path>
git diff --stat <base>...HEAD
.claude/bin/codex-run review --base <base>     # the lot's base ref, not main
```

**A lot run ends at §6.** It gets one pass — §7 decides no cycle for it, and §8 pushes nothing, because the lot has no PR: the integrator fixes what survived in the worktree and merges the lot into the feature branch. Everything from §2 to §6 is identical.

## 2. Launch both — in one message

Concurrency is the point; two tool calls in a single message, never sequentially.

**The Claude review** — the `oss-reviewer` agent, at the tier `AGENTS.md` § Reviewer tiers gives this diff where that section is on, else at the model its frontmatter pins. That pin is `opus`, so Opus needs no override and Sonnet is an explicit one:

```
Agent(subagent_type: "oss-reviewer", prompt: "<scope + file list + what the branch is trying to do>")
Agent(subagent_type: "oss-reviewer", model: "sonnet", prompt: "<same>")   # only where § Reviewer tiers is on: presentation front-end, or a mechanical diff
```

**Where `oss-reviewer` is not installed** (the review module is off: `.claude/agents/oss-reviewer.md` is absent), run a `general-purpose` agent on Opus instead, here and wherever the skill says `oss-reviewer` below. Its prompt carries the scope and file list, what the branch is trying to do, `AGENTS.md` § Conventions and § Security, and `docs/review-gate.md`, which it reads whole before it reports, and the instruction to flag any weakened or deleted test assertion:

```
Agent(subagent_type: "general-purpose", model: "opus", prompt: "<scope + file list + what the branch is trying to do + AGENTS.md § Conventions and § Security + read docs/review-gate.md whole before reporting + flag any weakened or deleted test assertion>")
```

An assembled lot diff is Opus whatever its lots ran at — a composition defect is the one no lot review could have seen. **Name the model you ran in the report**; a review whose model is not stated cannot be weighed.

**Codex review** — `.claude/bin/codex-run`, the repo's only Codex entry point (`AGENTS.md` § Codex, and `docs/codex.md` for the flags it pins):

```bash
.claude/bin/codex-run review --base main        # clean tree
.claude/bin/codex-run review --uncommitted      # dirty tree
```

Launch it with the Bash tool's own `run_in_background`. It prints `thread_id=` and `output=<path>`, and exits non-zero unless the run actually finished — a Codex that opened a thread and died is a reviewer that said nothing, not a reviewer that found nothing.

**Never a free-form Codex turn used as a review.** That was the `codex-rescue` trap and it outlived the plugin: `codex exec review "<prompt>"` is accepted and silently becomes an unscoped `Custom` target, and the `codex` tool from `codex mcp-server` is the same thing with extra steps. Both lose the diff scope and the verdict.

For the design and the tradeoffs rather than the defects, add a third pass with `codex-run ask` carrying the diff you scoped yourself — `review` cannot take custom instructions and a scope at once. It costs a full extra run, so only when the human asks.

## 3. Collect Codex

Read the `output=` path the run printed. Poll spaced out, not in a tight loop.

**Codex returns prose, not JSON** — `[P1] summary — path:line` blocks with a paragraph each. `--output-schema` is accepted on the review path and then ignored (openai/codex#38545), so do not add it and do not write a parser expecting objects.

If the run exits non-zero or returns nothing usable, say so and continue with the Claude reviewer's findings alone — one reviewer's silence is a fact to report, not a reason to stall.

## 4. Cross-challenge — each finding goes to the other model

A reviewer is a bad judge of its own claim. Send **Codex's findings to the Claude reviewer to refute, and its findings to Codex to refute** — the model that did not write the claim is the one that argues against it.

Batch per side, not per finding: one call carrying that side's whole list. Both calls go out in a single message.

**Codex findings → the Claude reviewer:**

```
Agent(subagent_type: "oss-reviewer" (or the §2 fallback), model: <same model as §2>, prompt: "Refute each of these findings against the real code. For each: quote the code that confirms or refutes it, and state a concrete failure (inputs/state → wrong output) or say there is none. Default to REFUTED when uncertain. <findings>")
```

**Claude findings → Codex** — `ask` is correct here (a free-form claim, not a diff review); it forces `--sandbox read-only`:

```bash
.claude/bin/codex-run ask "Refute each of these findings against the real code in this repo. For each: quote the code that confirms or refutes it, and give a concrete failure scenario or say there is none. Default to REFUTED when uncertain. <findings>"
```

Then read its `output=` path as in §3.

Skip the challenge for findings **both reviewers raised independently** — that cross-check already happened. Everything else gets challenged, including findings that look obviously right; the ones that survive an adversarial pass are the ones worth a fix cycle.

A challenge is evidence, not a verdict. The refutation is a claim too — you still read the code in §5.

## 5. Referee — the actual work

Every finding is a **claim to verify**, not an instruction to execute. Read the cited code before accepting anything — the original claim *and* its challenge. Then classify each one:

- **CONFIRMED** — you can state the failure concretely: these inputs or this state → this wrong output or crash. No concrete failure means it is not confirmed.
- **REJECTED** — quote the code that refutes it. Reviewers hallucinate guards that are absent and miss guards that are present.
- **DECISION** — a real tradeoff with no defect. The human's call; list it, do not silently pick.

Reading a finding against its challenge:

- **Both raised it independently** → strongest signal, fix first. Agreement is not proof: two models share priors and are wrong together often enough that you still verify.
- **Survived the challenge** → the challenger could not produce code refuting it. Treat as confirmed once you have read the code yourself.
- **Refuted with a quote** → dropped. Record which reviewer was wrong; one wrong about the same class of thing twice in a run earns less weight for the rest of it.
- **Neither the claim nor the challenge points to real code** → drop it, and _report the drop_. Dropping findings silently reads as "nothing was found there".

A claim about prose is a claim: a sentence in `AGENTS.md` or `docs/*` saying something is enforced, measured or refused is verified against the code like an assertion about a function.

Never accept a finding whose fix is to weaken a test, delete an assertion, or soften a guard. That is the fix inverted.

## 6. Fix what survived

Must Fix and Should Fix (🔴/🟡). 💡 Consider goes in the report, not into the code — this is a review pass, not a refactor.

A behavioral change ships with a test that fails before the fix and passes after — the 80% coverage floor in `AGENTS.md` still binds. So do the rest of the project rules: immutability, feature layout, explicit error handling, config through one typed module.

## 7. Decide the cycle, then docs

In that order, and the order is the point: **docs come after the last cycle, not after each fix.** Writing them before you know whether another cycle is owed means the next cycle reviews and invalidates them, which is what `AGENTS.md` pipeline steps 4-6 exist to prevent — review, freeze, docs.

**Decide the cycle from what the fixes actually changed**, `git diff --name-only` over the fix, not from how the run felt:

- Docs, comments, or a brand-new test file → **no second cycle.**
- Any production source file, **or any edit to a line of an existing test or fixture** → **run §2–§6 once more** on the new diff. A weakened assertion is exactly what that cycle catches.

`AGENTS.md` § Review cycle owns this rule; read it there, not off your own reading of your fix.

The budgets — what a lot run spends, what the assembled diff spends, and that only a finished review counts as a cycle — are in `docs/standards.md` § Review budgets; the two cycles after this pass are conditional on the rule above, not a budget to spend, so the common shape is one review. A lot run does not reach this section at all (§1). Stop earlier the moment a finished cycle produces no surviving finding. Report which branch you took: "fixes were docs and a new test file only — no second cycle" is a decision the reader needs, not a silent skip. Hitting the cap writes a named residual into the PR's `## Limitations`, and the same residual, in plain words, under « À savoir » in the body's French recap (§8).

**Once no cycle is owed, write the docs (§8).** The review runs no `make all` of its own: the gate runs once, just before `land` marks the pull request ready, and only when `local-gate check` says run (`AGENTS.md` § Gate). Report a gate only if one ran, with what it printed and the coverage number; one that did not run is reported as not run, never as green.

## 8. Docs, then land the fixes on the PR

Update `AGENTS.md` / `docs/*` for anything the fixes changed about how the project works, rewriting the affected section as a clean whole. Docs belong in the same commit as the code.

Then **commit and push what survived, onto the branch under review** — the same branch, so the open PR carries the fixes rather than leaving them on a laptop. A review whose result never reaches the PR is a review nobody else can see, and the next reader diffs the reviewed code against a comment describing code that no longer exists.

- Stage explicit paths, never `git add -A`. Conventional-commit format, no attribution trailer, no issue-reference footer.
- **No `make all` before this commit**: a commit runs no gate (`AGENTS.md` § Gate); the run that counts is `land`'s, on the head it marks ready.
- One commit for the review pass is usually right; split it when the fixes are unrelated to each other. The message says what the review found, not "address review comments".
- Push to the same branch (`git push`), then update the PR body: the findings, and what was refuted or dropped and why. A reviewer reading the PR later should not have to reconstruct that from the commits. **When the body carries a `## Récap en français`, every edit of the body updates it too** (`AGENTS.md` pipeline step 9; a project that runs the pipeline has one on every body): a residual added to `## Limitations`, or anything a human must now act on, also goes under « À savoir » in plain words, since the recap alone is what a human decides on. Where the project carries that rule, check the result with `python3 .github/scripts/recap.py --profile pr <body file>` before `gh pr edit --body-file`; the checker refuses an old-format body until it has a recap. The recap is owed wherever the project's AGENTS.md carries the recap rule (the pipeline module on): an old-format body gains a `## Récap en français` the first time it is edited, and only a project without that rule edits the body as it is.
- **The PR stays a draft**: push the fixes to it and never run `gh pr ready` — `land` marks it ready, once, where the project has it (`.claude/skills/land/SKILL.md` § Ready for review). If the branch has no PR yet, open one as a draft. If the work is not on a branch at all, say so and stop — do not commit to `main`.

**Do not merge**, and do not close the PR. Landing the fixes is the review finishing its job; deciding the change ships is the human's.

## Report shape

Open with **which door this run came through** (§ above) — and if it was door
three, your own judgement, the one-line reason. First line, before the findings:
it is the only part of the report a human can use to overrule the decision to
spend two reviews here.

| Finding | Raised by | Challenged by | Verdict | Action |
| ------- | --------- | ------------- | ------- | ------ |

Then, in order: what was dropped and why (naming the quote that refuted it); what needs a human decision; the gate output if a gate ran, or that none did; and **the commit SHA that carries the fixes, with the PR it went to**. No SHA means the review is unfinished — say that instead of summarising as if it were done.

## Never

- A free-form Codex turn used as a review (see §2) — `codex exec review "<prompt>"`, the MCP `codex` tool, or any sub-agent that shells out to one. All three drop the diff scope
- `git commit --no-verify`, `git push --no-verify`, `git add -A`, or a commit on `main`
- Reporting a gate that did not run as one that passed
- **Ending the review with a fix uncommitted** — a finding you fixed only in the working tree is a finding nobody else will ever see, and the next reader diffs reviewed code against a report describing code that no longer exists. If something genuinely blocks the commit, say what and stop there; do not report the review as complete.
- Merging the PR, or closing it — §8 lands the fixes and stops there
