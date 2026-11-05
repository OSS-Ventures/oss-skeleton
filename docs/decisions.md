# Decisions — the archive: what was tried, what replaced it, and why

`AGENTS.md` states rules and stays lean. This file holds the history behind
them up to the change that closed it: the version that failed, the
measurement that showed it, and what was put in its place.

**This file is closed.** No entry is added to it any more; new decisions go one
file each in [`decisions/`](decisions/README.md). An entry here is still never
edited into agreement with a later change — a new file in that directory
supersedes it.

## Plan gate: an empty marker proved nothing

The first `plan-challenge-gate.sh` accepted any file at the marker path, so an
agent could satisfy it with `touch`. That proves nothing, and it teaches
something worse — that the way past a `deny` is to manufacture the evidence, a
habit which generalises to every guard added later.

Replaced by a marker that must contain a thread id, checked against two legs
(`docs/codex.md` § The plan gate). The gate still stops a rushed agent and never
a determined one; what changed is that the cheapest bypass is no longer the
first thing an agent thinks of.

## Plan gate: a probe through `node` denied every plan

The second version verified the thread by shelling out to a plugin's Node script
(`codex-companion status <job>`). Hooks get a minimal `PATH`; a Homebrew or
version-manager `node` is not on it; the probe exited 127 for "command not
found", and the hook reported "Codex does not know job `<id>`" — denying *every*
plan while blaming the evidence for a missing tool. Its suite could not catch it,
because the stub it ran was a `.mjs` executed *through* `node`.

Two lessons kept. **A fail-open promise is only as good as the case that strips
the tool from `PATH`** — every hook suite now has one. And the better fix was
removing the subprocess rather than adding a check for it: the gate reads its
evidence out of two files instead of probing a process for it. It still shells
out to `jq`, `sed`, `find` and friends — that is the fail-open `docs/guards.md`
documents — and the contrast that mattered was with the plugin probe, not with
`/bin`.

## Codex: the plugin gave way to a repo-owned launcher

Every Codex call used to go through `openai/codex-plugin-cc`, resolved by
globbing a version directory inside `~/.claude/plugins/cache/`. A repo whose
purpose is to be cloned should not depend on a plugin the clone may not have.

The plugin was removed from this repo and uninstalled globally, and
`.claude/bin/codex-run` took its place: one script that pins the flags the CLI
needs, checks the version floor, and writes the receipt the plan gate reads. The
six CLI behaviours that made a script necessary are the trap table in
`docs/codex.md`; four of them were found by Codex itself objecting to the first
draft of the migration plan, and three of those were reproduced before being
accepted. The first draft's headline feature — structured JSON findings from
`--output-schema` — turned out to be imaginary.

The plugin's `codex-rescue` agent was the shape to avoid: a sub-agent shelling
out to a free-form Codex turn used *as* a review, which loses the diff scope and
the verdict. Any free-form run used that way — including `codex exec review
"<prompt>"` and the MCP `codex` tool — is the same trap without the plugin.

## Review cycle: the docs-only stop, and its price

Measured on one real run, three review cycles produced findings in prose ONLY,
and each was an error introduced by the previous cycle's own fix: more prose
written each round, more surface for the next round to find. A treadmill, not a
convergence.

So a fix that touched only docs, comments, or a brand-new test file ends the
cycle. The price is that a false sentence in a comment or a doc ships and lives
until somebody reads it; paying it down belongs upstream, in the two prose rules
of `AGENTS.md` § Conventions, not in extra cycles.

## full-review: the lock that made the rule unusable

The skill carried `disable-model-invocation: true`. That made the rule
unbreakable and also unusable: a user asking an agent for a full review could
not get one. The lock was replaced by prose — three doors, each of which must be
named in the report — which is weaker on purpose: it binds as far as it is read,
and a decision that has to state its ground can be overruled next time.

## Gate: parallel by default, measured

`make all` recurses with `-j`. Measured on four stub targets sleeping a second
each: **4.06 s sequential, 1.09 s through `all`** (`make -f <stub> lint types
coverage iac` vs `make -f <stub> all`). `--output-sync` arrived in GNU make 4.0
and macOS ships 3.81, so the `Makefile` detects it rather than assuming it.

## ECC rules: two copies of one file disagreed on a checkable fact

Measured on one machine with both `~/.claude/rules/common/` and
`~/.claude/rules/ecc/common/` present, ten files each:

```bash
diff ~/.claude/rules/common/git-workflow.md ~/.claude/rules/ecc/common/git-workflow.md
# < Note: Attribution disabled globally via ~/.claude/settings.json.
# > Note: To disable co-author attribution on commits, set "includeCoAuthoredBy": false …
```

Two loaded rule files contradicting each other, neither obviously stale, nothing
type-checking either. Hence the rule: one rules directory, and when ECC's
guidance and `AGENTS.md` disagree, `AGENTS.md` wins.

## Reviewer: `code-reviewer` collided with ECC's, renamed `oss-reviewer`

ECC ships an agent named `code-reviewer`; so did this repo. Measured once,
Claude Code 2.1.258: spawning `code-reviewer` got ECC's (CRITICAL/HIGH
vocabulary, no mention of `AGENTS.md`). That was not evidence against the
documented precedence — the sub-agents docs rank `.claude/agents/` above
`~/.claude/agents/` — because the project file had never been loaded:
`.claude/agents/` was created mid-session, and the docs name that as the one
case their file watcher does not cover. `/reload-skills` picked it up, though
its docs mention only skills and commands.

The rename makes precedence moot. The fact worth keeping: **a clone's first
agent file needs `/reload-skills` or a new session before it can be spawned.**

## The blocker: three review cycles, three sets of holes, all in the same place

`dangerous-actions-blocker.sh` matched its patterns as substrings of the whole
command, and it refused two separate commits *whose purpose was to document those
very patterns*. Its second version said "command position" in its header and
still matched substrings per segment, so it refused every `rm -rf` on an absolute
path — the scratch directory included — while `git push -f origin main` walked
past an exact-string pattern that knew only `--force`. The header claimed one
thing, the code did another, and the suite of 27 cases tested neither.

The rewrite tokenises with `shlex` and resolves the command word. Each review
cycle found a place that resolution lost it:

| Cycle | Shapes that walked through | Why |
| ----- | -------------------------- | --- |
| 1 | `cd /tmp⏎rm -rf /`, `sudo mkfs.ext4`, `timeout 5 rm -rf /`, `then rm -rf /` | A newline was whitespace, not a separator; the command word was the first token of a segment |
| 2 | `cat <(rm -rf /)`, `env -u FOO rm -rf /`, `coproc mkfs…` | Process substitution was not a separator; a wrapper option with a separate value left the value as the command word |
| 3 | `env -S 'rm -rf /'`, `sh -c '…'`, `echo x &>> /dev/sda`, `printf x 1<> /dev/sda`, `rm -rf $HOME/../*`, `time -o f sudo rm -rf /`, `busybox rm -rf /usr` | A command string in an option value was skipped as opaque; two redirect forms were missing and fell through into being separators; a home prefix returned before normalising; `time -o` takes a value; a dispatcher runs the applet named after it |

**Every one of those had been caught, crudely, by the substring version.** A
guard whose parser is more precise than its predecessor is not automatically
stricter — it is stricter exactly where the parse is right, and silent everywhere
the parse is wrong, which is worse than a false positive because nothing
announces it.

Cycle 3 was the cap `AGENTS.md` § Review cycle sets, and its fixes therefore
shipped without a fourth cycle looking at them.

**Two reviewers were launched on each cycle, and the pair only actually completed
once.** Cycle 1: both ran, and overlapped on four findings. Cycle 2: the project
reviewer died on a session rate limit mid-run, so Codex alone finished, and the
overlap was zero. Cycle 3: the same limit was still in force, so that side ran on
a substitute model, and the two overlapped on one finding — `&>>`.

Five overlapping findings out of the whole run, which is the argument for
launching both rather than either: on the twelve that did not overlap, one
reviewer was the only thing standing between a shape and the guard. It is also
the argument for not reading an overlap count as a quality score. The cycle that
found the most, cycle 3, is the one where a rate limit meant neither reviewer was
the one the pipeline specifies.

That review run grew the suite from 27 cases to 125, and each shape above is one
of them — the figure at its last cycle, not the file's total today. Extract the
hook and its suite at `610482f` and run it; the 163 an earlier version of this
line claimed belongs to `0312a9c`, a later and unrelated change that closed the
git option-execution class documented under the next heading.

That correction is the rule in § Conventions catching its own author. The
present-tense total was true when written, so it read as safe; rewriting it into
the past tense without re-deriving it moved 38 cases onto the wrong commit and
made a false attribution out of a stale number, which is worse. A count of this
repo's own cases is not made safe by a tense — it is made safe by naming the run
and the command that reproduces it.

## `Bash(git fetch:*)` opened arbitrary execution, and the guard closed it

`Bash(git fetch)` as an exact match did not cover `git fetch origin`, so the most
common spelling prompted every time. Widening it to `Bash(git fetch:*)` fixed
that and opened something else, which Codex caught in review:

```bash
git fetch --upload-pack="touch /tmp/PWNED; git-upload-pack" ./src   # runs it
```

Git executes the value of `--upload-pack`, so a permission broad enough to cover
`git fetch <anything>` is a permission to run any command with no approval. The
payload looks ordinary because it ends with the real `git-upload-pack`, and the
fetch succeeds.

Two fixes were possible. Narrowing the permission back would have solved this one
spelling and left `git clone --upload-pack`, `git push --receive-pack` and
`git ls-remote --exec` untouched — none of them allowlisted today, all of them a
prompt away from the same thing. So the fix went in `dangerous-actions-blocker.sh`
instead: `--upload-pack`, `--receive-pack` and `--exec` refused on any git
subcommand.

**Then the fix was enumerated three times and was wrong three times.** This is
the useful part of the entry, because the pattern is more instructive than any of
the vectors.

| Round | Found | By |
| ----- | ----- | -- |
| 1 | `--upload-pack` on a fetch | Codex, reviewing the widened permission |
| 2 | `-c core.sshCommand`, `-c alias.X=!<cmd>` | me, checking the class before shipping round 1 |
| 3 | `-c core.fsmonitor`, `-c pager.<cmd>`, bare `-c protocol.allow` | the project reviewer, probing round 2 |
| 3 | `--upl` — git accepts any unambiguous long-option abbreviation | Codex, same cycle |

Every one reproduced executing a command. Round 3 also caught round 2 *creating*
a false positive: scanning every token for `--upload-pack` refused
`git commit -m "--upload-pack=x"`, the guard firing on its own documentation
again. (#286 later made that refusal deliberate again, as a cost of refusing what the guard cannot read: `git commit -m "--upload-pack=x"` is a block case, `git commit -F` its allow partner.)

**So the design changed instead of the list growing a fourth time.** `git -c` is
now an allowlist: only keys that cannot name a program pass, everything else is
refused with a message to ask a human. `git config` has too many program-naming
keys to enumerate, and a blocklist fails open on the one nobody thought of. The
command-bearing options are matched by prefix, and free-text option values are
skipped.

**Three rules this leaves.**

1. Widening an allowlist entry and checking that the guard covers the new surface
   is one decision, not two. The permission and the guard are the same fence.
2. **When a second cycle finds the same class again, change the design rather
   than extending the list.** Two data points in one class is the signal; a third
   patch is how you get a fourth.
3. An allowlist that refuses something harmless costs a question. A blocklist
   that misses something costs a command running unseen. For a guard, pick the
   first.


## The review cycle: what a council took apart

The cycle produced three rounds of patches on one defect class (see the entry
above), then hit its three-cycle cap with holes still open — found the next day
by an unrelated review of adjacent code. Four voices were convened on how to fix
that, and the surviving proposal was then attacked by Codex and by a sub-agent
with read access to this repo. **Four of six original points did not survive**,
which is the useful part of this entry.

### What stands

| Rule | Enforced by |
| ---- | ----------- |
| The guard's completeness target is what the permission allowlist auto-approves, plus the wrappers the matcher strips | prose, plus the bound being finite |
| The reviewer gathers `main...HEAD` | one line in `.claude/agents/oss-reviewer.md` |
| Only a finished review counts as a cycle; a dead, rate-limited or substituted run is a retry | prose |
| A fix lands the blocking input and one that must remain allowed | prose |
| Docs after the source freezes — pipeline 4, 5, 6 | the step order itself, plus `docs-check` |

### What was rejected, and by what argument

- **"No counter — stop when a cycle produces no finding."** Mine. Termination
  would run through "fix what survives", and the fixer decides what survives, so
  the fastest exit becomes rejecting every finding. Worse: a degraded reviewer
  returning zero is indistinguishable from convergence. Both a rate-limited
  reviewer and a substitute model occurred in the session that produced this
  entry. The fix was not an argument about counters but a **health state** —
  count finished reviews.
- **"The reviewer states the invariant violated."** A vacuous invariant ("the
  guard blocks dangerous input") satisfies the rule and constrains nothing. The
  repo-reading challenger went further and showed the third round *did* state a
  true invariant, in a comment, and still shipped a three-entry blocklist beside
  it. Kept in weaker form, in the reviewer's own file: name the class and the
  boundary when a finding could have siblings, and do not inflate a narrow one.
- **"A second fix that only extends a list means redesign."** It fires on the
  right move: widening an allowlist *is* a list extension, so the rule would
  demand redesigning the very fix it exists to produce. Also gameable by wrapping
  an entry in a helper. Dropped; the lesson survives as history, above.
- **"Prose findings are fixed by subtraction, net doc lines ≤ 0."** Line count
  has no relationship to truth, is gamed by rewrapping, and discourages the
  longer properly-qualified correction when that is what a wrong sentence needs.
  And in this repo agent instructions are executable policy: "never re-reviewed"
  would be an escape hatch for a policy regression.

### The measurement that reframed the whole thing

Asked which of fourteen command-executing git forms the allowlist actually
auto-approves, the answer was **two** — `git fetch --upload-pack=<cmd>` and its
abbreviation. The vendor docs settle why the rest are not: a trailing wildcard
requires the space before it, so `Bash(git diff:*)` does not cover `git
difftool`, and `git -c … fetch` does not begin with `git fetch`.

The count is itself a small lesson. Written by hand it came out "one of
thirteen", because an option and its abbreviation read as one form to a person
and are two to the matcher. `.claude/bin/allowlist-reach` now prints it, and the
script disagreeing with the sentence is how the sentence got fixed — which is
what § Conventions means by naming the instrument.

So two of the three patch rounds had hardened a surface that already prompted a
human. The guard was being asked to be a completeness oracle for all of git,
which is unbounded; bounding it to the auto-approved set made it finite.
`docs/guards.md` carries the detail.

**The rule this leaves**: before hardening a guard, check what is actually
reachable without a human in the loop. A guard is defence in depth for the
auto-approved surface; everything else has a prompt in front of it, and a prompt
is a real gate.

## The review cycle, challenged again: three proposals, nothing changed

A second attempt to fix the same two defects the council above left open — the
reviewer is blind to intent, and the cap counts the wrong unit. Two adversaries
with read access to this repo (Codex, and a Fable sub-agent) attacked each round.
**Every proposal died and no rule changed.** The entry exists because the
arguments that killed them are reusable, and because two of the proposals were
already in `AGENTS.md`.

### Round 1 — the author writes a completeness target

The proposal: a change states what class of input it must handle before review;
the reviewer attacks the target first; termination is "the target stopped
moving". Three arguments, all accepted:

- **A target written by the fixer is stable when it is vague.** The metric is
  maximised by the worst behaviour: "handle command execution correctly" never
  needs revising, so the laziest author terminates first.
- **Handing the reviewer the author's frame first anchors it.**
  `.claude/agents/oss-reviewer.md` already warns that *"inheriting the frame is
  how the next instance of the same class survives another round"*, and this
  would have made that frame the reviewer's opening input. Scope becomes a
  permission slip.
- **The target is downstream of the finding, not upstream.** The good bound in
  the motivating run — "what the permission allowlist auto-approves" — was only
  writable *after* `.claude/bin/allowlist-reach` measured it, and the
  hand-written version of that same count was wrong. Round 1's honest target
  would have been "every way git can execute a command": stated with confidence,
  and unbounded.

The third argument also kills the repair that suggests itself — *make the target
an enumeration rather than a sentence*. The instrument was an output of the
cycle. A round-0 rule cannot require an artefact that exists only because rounds
1 to 3 happened.

### Round 2 — the reviewer states the bound it searched

The survivor of round 1, moved to the adversary's side: the reviewer ends its
report with `Searched:` / `Not searched:`, and a cycle whose bound differs from
the last is not converged. It reads better and dies on this repo's own data.

**The motivating run refutes it directly.** Cycles 1, 2 and 3 all searched one
class — shell command-word resolution — and each found new instances (the table
in *The blocker*, above). A `Searched:` line would have read identically three
times, and the rule reads a stable bound as convergence. It would have signalled
"converged" at exactly the point where nothing was converging.

**An honest `Not searched:` cannot hold the useful half.** A reviewer that knows
it did not exhaust class X is holding an instance of X — that is a finding, and
the pre-report gate already requires it be written as one. What remains is scope,
and the scope entry covering the real holes of that run would have been
`Not searched: unchanged code` — which the reviewer is *told* to skip, and which
is true of every review ever run. A residual that fires on every PR signals
nothing.

**Both fields fail the same way, in opposite directions.** `Not searched` is an
unbounded complement; `Searched` is an unmeasured claim. The block cannot
distinguish a thorough review from a cursory one described convincingly, and
because omitting it would downgrade a run to a retry, the cheapest compliant
output is vacuous — the failure that killed "state the invariant".

A path manifest checked against `git diff --name-only` was the one form that
escapes, because its trigger is mechanical rather than a judgement of adequacy.
It was dropped for a different reason: Codex returns prose and cannot emit the
block, so the retry rule would classify every Codex leg of `full-review` as a
retry — and retries are capped nowhere.

### Two proposals were already the rule

"Raise the cap and make it a circuit breaker" and "re-key the residual on
completeness, not just unresolved findings" are both already in `AGENTS.md`
§ Review cycle, which says the cap is a budget rather than evidence of
correctness and asks the residual for *"which findings are unresolved, and what
completeness was not established"*.

The premise behind the second was also wrong on the facts. The motivating
cap-out's zero-finding cycles were a reviewer that died on a rate limit and a
substitute model — both already classified as **retries, not cycles**. Nothing
had "stopped producing findings".

Both errors have one cause, and it is not the process: the proposals were derived
from memory of the session rather than from the file. `AGENTS.md` is large enough
that its own author re-derives its contents wrongly — which is what § LLM Docs
says about libraries, turned on the rules file itself. **Re-read the section
before proposing to change it.**

### What is owed instead

The weak-form fix the council kept — *report the class and the boundary, not just
the instance*, in the reviewer's own file — has **zero runs behind it**. Adding a
second mechanism to the same defect before measuring the first is what this repo
refuses when a guard extends a blocklist twice, applied to its own process.

So the next move is data, and the population and instrument are these: over N
real reviews, a post-merge defect landing in a file the reviewer never opened
means a bound would have carried something; a defect in a file it did open, or
outside the diff entirely, means the bound was never the missing part. Until
those runs exist, the honest state of this question is **open, and unmeasured**.

**The rule this leaves**: a process change is a claim like any other. Before
adding a mechanism, name the run it would have caught — and check it against what
that run actually did, not against the memory of it.

## Parallel lots: requested, unmeasured, and what Codex took out of it

`AGENTS.md` gained **lots** — a plan names the pieces several builders can build
at once, each in its own worktree, each getting one review. It was **requested**,
not derived from a run that went wrong, and the entry above asks a process change
to name the run it would have caught. This one cannot: a skeleton has no past
feature builds to replay. That is the honest status, recorded rather than dressed
up as a derived fix.

Codex was asked to attack the plan and returned nine objections. **Eight changed
it.** Five rewrote something worth recording:

| Objection | What it changed |
| --------- | --------------- |
| Exclusive file ownership does not make a shared tree safe — formatters, generators, snapshots, lockfiles, build directories and whole-repo test runs all cross lot lines | A worktree per lot, where the plan had said one tree was fine |
| "A lot's own diff" does not exist in a shared uncommitted tree: the reviewer gathers the whole branch, and a file list is not a semantic diff | Same fix — the worktree is what makes a lot's diff real, and the caller names its base |
| The plan conflated issue tasks, lots, commits and PRs; a checklist task is ticked when it merges to `main` through a PR, which a lot never does — it merges into the feature branch | "Lots are an execution plan, not a delivery plan" — never checklist items, never ticked |
| "One cycle per lot" broke the cycle/retry vocabulary the two entries above spent a council establishing | Renamed to a *lot review*: one pass, and a dead or substituted run is a retry there too |
| Seams fixed up front assume the architecture is already known, and "two lots touching one file are one lot" collapses a feature the moment a barrel export or a lockfile is involved | Registry files belong to the integrator; a lot that finds a seam wrong stops and reports instead of adapting around it |

Three more landed as single clauses rather than as redesigns: **portability**
(step 2 sends a sequential agent down a sequential path and names § Sub-agents as
skippable), the **concurrency cost** (a wave ends at its slowest lot, and its
width is capped by what one agent can brief and integrate), and the **process
record** this entry and issue #19 are.

One objection was rejected on the facts:

- **"Replay two or three past builds before changing policy."** The right
  instinct, and there is nothing here to replay. Recorded as unmeasured instead,
  with the population below.

Two proposals from Codex's own "smaller approach" were rejected too:

- **"Drop lot reviews; review only the integrated diff and measure first."** A
  fair argument — the integrated cycle does cover the same code — and overruled
  by the request, which was explicitly a per-builder review capped at one. What
  survived is a narrower claim than the plan first made for it: a lot review buys
  the *next wave* not building on unread code, not defect-catching in general.
- **Dependency-graph readiness instead of waves.** More precise, and it does not
  render in a GitHub checklist. The barrier cost is written down instead.
Codex never proposed a **formal concurrency budget** — objection 8 observed that
the plan silently *assumed* one. What landed for it is the qualitative bound
above: the slowest lot sets the wave, and the width is capped by what one agent
can brief and integrate. A stipulation, not a measurement, and written as one
after a review caught it quoting a bare number. It is recorded here because a
first draft of this entry filed the criticism as a proposal, and the run it cites
is gitignored — so this paragraph is the only thing a later reader can check.

**What would settle it**: over N real parallel builds, count integration
conflicts, reviewer retries, and defects the lot review caught that the
integrated cycle would not have caught anyway. If that third number stays zero,
the lot review is ceremony and the per-lot cap should be zero rather than one.

## Waves over dependency readiness: the recorded reason does not discriminate

The entry above rejects "dependency-graph readiness instead of waves" because it
"does not render in a GitHub checklist". That reason cannot do the work it was
asked to do. `AGENTS.md` § Spec says lots "are not checklist items and are never
ticked" — and the *same* Codex round is what put that line there. The checklist
tracks what merges to `main` through a PR; a wave does not render there either.
So the stated reason eliminates neither option.

The discriminating reason exists and was never written down. **A wave is
expressible as ordered prose a sequential agent can follow** — the portability
clause of that same entry — and **a dependency graph is not**: it needs a
per-lot dependency declaration, and the five-item lot brief (goal, owned files,
readable files, seams, tests) carries none. That missing field is the
representation the proposal quietly assumed it did not need.

A second proposal died on the same fact, and is recorded here because it looked
cheap. **"A barrier only where the next lots consume a seam the current wave
produces"** fires never: § Spec decides seams *before the fan-out*, so no lot
produces one. The rule dispatches every lot at once and deletes the wave
wholesale — the opposite of the checkpoint it was written to preserve. The real
inter-wave dependency is on *implementation*, which is exactly the declaration
the brief lacks.

Nothing here reopens waves. What changes is the ground they stand on:
portability, and a representation nobody has written — not a checklist that
never held them. Both claims were put to Codex and to a Fable sub-agent, which
agreed on this one and disagreed elsewhere; the counts that would settle any of
it remain the ones the entry above names, and are still unmeasured.

## Reviewer model read off the diff, and both reviewers on every lot

Two changes to § Review cycle, both **requested**, neither derived from a run
that went wrong — the same honest status the parallel-lots entry above carries,
and for the same reason: a skeleton has no feature builds to replay.

**A lot now gets both reviewers instead of one.** The per-lot budget is unchanged
at one pass; what changed is that the pass is a scoped `full-review` — Codex and
`oss-reviewer`, each side's findings handed to the other to refute — rather than
a single `oss-reviewer` call. The argument for it does not depend on model
quality: a lone reviewer's findings arrive unchallenged, so a hallucinated guard
and a real defect land in the same table with the same confidence, and the
integrator pays a verification pass on both. The lot is also the place where that
costs most, because its single pass is the only reading the code gets before the
next wave builds on it.

**The assembled diff starts at that depth rather than choosing it.** It was
"three cycles maximum, at the depth the three doors decide"; it is now one
`full-review` on Opus, then at most two further cycles, each owed only by the
re-review rule. Three finished reviews stays the ceiling, so the cap did not
move — what moved is which review is mandatory and which are conditional. The
common shape is now one review, not three, because a tests-and-docs-only fix
buys no cycle and the cross-challenge is what a second cycle used to be for.

**The Claude reviewer's model is now read off the diff** (§ Reviewer tiers) where
it was pinned to Opus for every review. The override is deliberately downward
only — `oss-reviewer` still pins `opus` in its frontmatter, and Sonnet is an
explicit `model:` argument — so the failure mode of forgetting it is the dearer
reviewer, not the cheaper one. The requested example was "front-end reviews could
be Sonnet"; what landed is narrower, because a directory is not a risk level: the
tier is read from what the code *does*, and a component that interpolates
untrusted HTML or decides what a user may see is on the Opus row whatever folder
it sits in.

**What this costs, stated because the entry above already flagged the risk.** The
parallel-lots entry says that if a lot review never catches a defect the
integrated cycle would have caught anyway, "the lot review is ceremony and the
per-lot cap should be zero rather than one". This change makes that ceremony
twice as expensive per lot. The tier table is what pays for it — a Sonnet lot
review plus Codex is not obviously dearer than the Opus single pass it replaces —
but that is an argument, not a measurement, and no benchmark here compares the
two. The counts that would settle it are still the ones that entry names.

## The plan gate never read what the Codex run was, so a review satisfied it

`.claude/hooks/plan-challenge-gate.sh` checked the receipt's `cwd`, its
`finished_at` against a two-hour window, and the rollout Codex wrote. It never
checked the `kind` the receipt had carried since the launcher was written. So any
`codex-run` finishing in the checkout inside the window passed the plan gate, and
the one that actually occurs is `codex-run review`: **a code review counted as a
plan challenge.** Measured in the clone where it was found —
`cat .codex-runs/receipts/* | grep '^kind=' | sort | uniq -c` — 12 `kind=review`
beside 11 `kind=ask`.

This is the third time this one hook has proved less than the prose above it
claimed. The first was an empty marker anyone could `touch`; the second a probe
through a `node` the hooks could not find. Both entries are above. The pattern
worth naming is not the hook's: **each version checked the evidence's shape and
not its subject**, and each time the gap was found by someone looking at
something else.

**How it was found**, because the route matters more than the bug. A proposal was
on the table to give § Plan challenge a *second adversary* — Codex plus a Claude
sub-agent — after the review path gained two reviewers. The proposal was put to
both. Both rejected it, and the Codex leg rejected it by arguing that enforcement
should be fixed before an unenforced leg is added — which is when the missing
`kind` check surfaced. The proposal was dropped and this replaced it.

### What was rejected, and by what argument

- **The second adversary itself.** Four grounds survived verification. It named
  no run it would have caught, which is the rule the entry above leaves; its two
  cited precedents both record the two adversaries *agreeing*, on rejection,
  rather than one catching what the other missed; § Reviewer tiers cannot
  classify a plan, because it is read from what code does and a plan has no diff
  yet; and the tier default it proposed was already the rule. The deeper one:
  both recorded defects in this path are enforceability, and the answer proposed
  for them was a leg nothing could enforce.
- **A canonical plan hash, validated by the hook.** Codex's own alternative, and
  the most attractive rejected idea here. It cannot work while § Plan challenge
  requires folding surviving objections into the plan: the plan reaching
  `ExitPlanMode` is then *by design* not the plan that was challenged, so strict
  matching would deny exactly those plans whose challenge did something. The
  bound is stated in `AGENTS.md` instead, per § Hooks.
- **Accepting `kind=ask`.** One character cheaper and it narrows the hole rather
  than closing it: § Codex spends `ask` on refuting review findings and on second
  opinions, so the gate would still take any free-form turn. A dedicated mode
  makes the receipt state what it was for.

### Two things the review found that the fix rests on

Both came from mutation, not from reading, and both are now pinned by tests
rather than by comments.

- **`kind=` must be written before `cwd=` and `run_dir=`.** With
  `CODEX_RUNS_DIR=".../runs\nkind=challenge"`, the receipt really does end up
  with two `kind=` lines; the gate's `head -1` reads the genuine one only because
  the launcher writes it first. Reorder that block and the leg is spoofable with
  an environment variable.
- **A deny message rewritten to satisfy an assertion is not automatically an
  inverted fix, and this one was forced.** The message read `was a "review" run`
  and `jq --arg` JSON-encodes the quotes, so no test could assert it without
  guessing the escaping. It reads `was kind=review` now, and the three cases
  assert three distinct modes where they had shared one substring — so any two of
  them could previously have been deleted with the suite still green.

## `terraform apply` moved to the agent, and the first four attempts were too big

§ Applying said "You never run `apply`." The human asked for that to change,
having been shown the mechanism argument behind it, and reaffirmed. What follows
is not the decision — that was theirs — but the four shapes it took before one
was small enough to be right.

**What the old rule was protecting.** Neither form of `apply` leaves a usable
confirmation: a bare one re-plans, so what runs is not what was shown, and a
saved one skips the prompt because Terraform *"interprets the act of passing the
plan file as the approval"*. Handing the command to the human restored someone
reading the diff — and carried the execution environment with it, which is the
half a prose relaxation drops silently.

### Attempt 1 — prose. Killed by `codex-run challenge`

Three conditions in § Applying: the human has seen `terraform show`, the
confirmation came after, and it names that plan. Three of four CRITICAL
objections held.

- **Consent tied to a mutable pathname.** `plan A → show → confirm → replace the
  file with plan B → apply it` satisfies every condition. Same defect as the plan
  gate two entries above: that receipt named a thread without recording what the
  run *was*.
- **"Confirmed after seeing the diff" is self-graded** — the shape § Review cycle
  refuses when it reads re-review depth off the diff rather than off the fixer's
  account.
- **`TF_CLI_ARGS_apply` and its siblings inject flags the approved command never
  showed.** Verified: `.claude/settings.json` allowlists `terraform plan` and
  `terraform show` with arbitrary arguments.

### Attempts 2 and 3 — a launcher, reviewed three times, blocked three times

284 lines and a 455-line suite, pinning the workspace, a cloud-identity probe,
four Terraform environment variables, a plan age, an atomic claim and a
consume-on-artifact / refuse-on-ambient taxonomy. Three full-review cycles, the
cap, and the pattern across them is the entry:

| Cycle | Verdict | What was actually wrong |
| ----- | ------- | ----------------------- |
| 1 | BLOCK | The code. `run` hashed a path, ran two probes, then applied the path — a reproduced apply of bytes the approved digest never covered, exit 0 |
| 2 | BLOCK | The test. The redesign held under a rebuilt race (60/60 refusals), but shipped without the case that fails before it: cycle 1's pre-fix arrangement passed all 67 cases, and so did `terraform apply ""` |
| 3 | BLOCK | The test again. `stat -f '%OLp'` is BSD-only, so `make harness` was green on the author's macOS and red on the `ubuntu-latest` runner that gates it — the worst failure § Gate names, in mirror image. Plus eleven checks still surviving mutation |

**The code converged and the evidence lagged one step behind at every cycle.**
Each cycle's suite was audited against the checks that existed *at that moment*,
so every check the fix itself introduced landed uncovered — 14 of 15 mutations
survived after cycle 1, 11 of 15 after cycle 2.

### Attempt 4 — delete four fifths of it

At the cap, § Review cycle offers a human or a redesign. The human asked the
question that produced the redesign: *why is this so complicated?*

The answer was in this file already. Attempt 2 was built against an adversary;
when that was challenged the threat model was settled as **the mistake, not the
intention** — and the adversary machinery was never deleted, only repaired. Most
of the defects across three cycles were in code the stated threat model does not
require:

| Layer | Defects it produced |
| ----- | ------------------- |
| The identity probe | comparing only its first line (`aws sts get-caller-identity` returns JSON starting with `{` for every account); a transient failure destroying a good approval; **and widening the race it sat inside** |
| The pinned environment set | an ambiguous `;`-joined key, three of four members with no test |
| The plan age window | a check-then-use gap between the check and the claim |
| The refusal taxonomy | one branch on the wrong side, and its own message printing `""` |
| The atomic claim | needed only for concurrent applies, which Terraform's state lock already refuses |

What replaced them is Terraform itself: a wrong workspace shows in the diff you
read, a second apply meets the state lock, a genuinely cold plan fails on the
state serial. **187 lines and a 318-line suite** (`wc -l .claude/bin/tf-apply
.claude/bin/tf-apply.test.sh`), half of the launcher being comment — 505 lines
against the 739 they replaced, so about two thirds.

**This one sentence has now been wrong twice, in the same way, and it is the
reason § Conventions asks for the instrument.** It first quoted 124 and 199,
measured before that cycle's fixes and never re-measured. Corrected to 178 and
306, it then said "still under two thirds", which the next cycle's own fixes
falsified while nobody was looking — 505 is 68% of 739, not under two thirds. A
figure and a *comparison* both go stale, and the comparison goes stale more
quietly, because re-running the command does not re-check the adjective.

**One move does three jobs**, which is the whole of what the deletion bought.
`run` **moves** the plan into a directory made for that run alone: `mv` is
atomic, so exactly one concurrent caller wins it; the source is gone, so nothing
can rewrite the file between the hash and the apply; and the directory is deleted
on exit, so no cleartext plan outlives the command. Attempts 2 and 3 spent an
atomic claim, a copy, a receipt, a `retire()` and a `cleanup()` on those three
properties separately, and leaked a plan on the paths where they disagreed.

### The rules this leaves, none of them about Terraform

- **When the threat model narrows, delete the machinery for the wider one.**
  Repairing it instead is what three cycles were spent on. The question "does
  this need to exist at all?" has to be re-asked *after* the threat model
  changes, not only before.
- **A suite is not evidence until every check has been mutated.** Not the checks
  you remember adding — every check, enumerated from the file, re-run after each
  change. The previous version of this sentence claimed "all fifteen checks" and
  a reviewer counted **23** refusal sites plus 2 traps, six of them uncovered —
  a false completeness claim inside the sentence that makes completeness a rule,
  which is the sharpest form of the failure this whole entry is about. It then
  happened twice more in the same sentence, which is why the numbers below carry
  their instrument: **the enumeration has to be blind to formatting**, or it is a
  claim about the pattern. The `grep -cE '\|\| die|; die |\) die |usage$'` this
  sentence used to quote needed particular spacing and so could not see an
  `else die`, an aligned `) die` or a `die` opening its own line — including the
  `-state` refusal added by the cycle that quoted it.

  Re-measured on the current launcher, population and instrument together:

  ```
  grep -vE '^[[:space:]]*#' .claude/bin/tf-apply | grep -cE '(^|[^a-z_])(die|usage)( |$)'
  ```

  **29 sites; neutralising each in turn (`die "` → `: "`) fails the suite for
  15.** The other 14 need a second question, because *surviving mutation* only
  says no case exercises a site — it does not say whether anything else would
  catch the condition. So the condition was **created**, one site at a time, and
  9 of the 14 refuse anyway: terraform absent, an unknown mode, `run` with no
  argument, an unwritable store, an unwritable plans directory, a hasher printing
  a non-hex digest (three sites), and an empty root key. **4 were not
  constructed** — the `mkdir`, `cd`, `mv` and `mktemp -d` failures at `91`, `97`,
  `150` and `170`, read off the code path to the next `|| die` rather than
  provoked. **1 was genuinely uncovered**: the `terraform version | head -1` in
  `check`, whose whole blast radius was one advisory `·` line from `make doctor`.
  That site is covered now — and the defect this campaign was not looking for
  was sitting inside it. See *The SIGPIPE that was rejected, then reproduced*.

  Two things fell out of running them rather than reasoning about them. The
  digest-validation trio is caught by the **store key**, not by `run`'s own
  digest check as first written — keying on the hasher means a hasher printing
  garbage now fails before terraform is invoked at all, which is a side effect of
  this cycle's fix and better than what it replaced. And an unwritable plans
  directory now prints the reaper's warning before the refusal that actually
  stops it, which is noise rather than a defect. **A first version of this
  paragraph said "each trace was run, not reasoned" after running exactly one.**
  It was corrected before merge by re-reading it against what had been done —
  which is the whole of what § Conventions asks, applied to the sentence that
  asks it.
- **Run the suite on the platform CI runs it on.** One `docker run` settles a
  portability question that a reviewer otherwise finds after the push. This was
  the repo's first `stat`, so nothing had established that a `make harness` suite
  must be GNU-clean.
- **`terraform apply` is still not blocked by anything**, and § Applying says so
  rather than claiming exclusivity it cannot enforce.

### The redesign's own review: right in the large, wrong in one place, and its prose was false

One full-review cycle on the small version returned 1 🔴, 4 🟡 and 2 💡 — against
1 🔴 + 6 🟡 + 5 💡 for the first cycle of the big one. The design held: the
deletions were confirmed correct, the `mv` was measured to earn all three of its
jobs (1 apply out of 40 concurrent, 0 leftover run directories, cleanup surviving
TERM/INT/HUP), and every escape tried against the digest-as-filename path was
refused.

**The 🔴 was a deletion that went one step too far.** Terraform state is
directory-scoped; the plan store was repo-scoped. A plan read in `terraform/` and
applied from the repo root landed in the wrong state file, at exit 0, and the
next plan proposed the resource again — reproduced end to end. The
working-directory binding had existed in the big version, and was deleted with
the environment machinery on the reasoning that Terraform covers it. It does not.
**The lesson is not "delete less" but "a deletion is a claim":** each layer
removed needs the concrete failure it now permits named and checked, and this one
was checked against the wrong mechanism.

**And the justification prose was measurably false in three places.** The
sentence licensing the whole redesign said Terraform covers a wrong workspace
"in the diff you read", a second apply "at the state lock", and a cold plan "on
the state serial". Measured: `terraform show` never names the workspace and two
workspaces' diffs of one config are byte-identical; the second apply is refused
by the *serial*, not the lock, which covers only concurrent applies; and a plan
backdated by a year applies cleanly when the state has not moved. All three
conclusions survive — Terraform hard-refuses a cross-workspace saved plan, which
is a stronger guarantee than the one claimed — but the reasons were wrong, and
they were repeated in three files.

That is § Conventions' rule about a "because X" being checked against X, applied
to the one paragraph that justified deleting a hundred and sixty lines — the
launcher's 284 down to 124, before three review cycles put 63 back. **A
deletion argued from a mechanism nobody measured is not cheaper than the code it
removes; it is the same debt in a shorter form.**

### The lean version's second cycle: no 🔴, and two lessons about evidence

Verdict WARNING — 0 🔴, 3 🟡, 3 💡 from one leg and 1 P1 / 3 P2 / 1 P3 from the
other, against 1 🔴 + 6 🟡 + 5 💡 for the big version's first. The design was not
challenged; every finding was a hole in a guard or a false sentence.

**A missing `cksum` silently reverted the previous cycle's 🔴.** The plan store's
key came from `printf … | cksum | awk …`, and with `cksum` off `PATH` the
substitution yielded the empty string, every Terraform root shared one store, and
a plan applied from the wrong directory at exit 0 — reproduced. The class is
sharper than the tool: **a substitution whose only consumer is a path fails open;
one whose output is validated fails closed.** The digest had the same shape two
functions away and failed closed, because its output is checked. So the fix is to
refuse an empty key, not to probe for `cksum`.

**The mutation population was defined so that three findings were invisible to
it.** The entry above states the rule as "every check, enumerated from the file"
and then names its population with a `grep` for *refusal sites*. The reaper, the
`chmod` and the default state-dir expression are not refusal sites, so no number
of mutations over that population could ever have reached them — and that is
exactly where three surviving mutations were found, including one that made the
tool die for every real user while the suite stayed green. **A completeness claim
is only as good as the enumeration behind it, and an enumeration by grep pattern
is a claim about the pattern.**

Two smaller ones worth keeping:

- **The `wc -l` figures were stale**, with the command quoted verbatim beside
  them disproving all three: measured before the review fixes and never
  re-measured. Quoting the instrument does not help if the number is old — the
  provenance rule in § Conventions buys checkability, not correctness.
- **The reaper's own test did not test the reaper.** It backdated a fixture with
  `date -u` and fed it to `touch -t`, which reads local time, so on a UTC+2 box
  the "47-hour" file was 49 hours old and both predicates matched it. The
  mutation pass caught it — restoring `-mtime +1` left the suite green — which is
  the first time that pass earned its cost on this author's own work rather than
  on a reviewer's report. Bracketed properly afterwards: `-mmin +1440` reaps 25h,
  47h and 49h and spares 23h; `-mtime +1` reaps only 49h.

### Cycle 3: the fifth appearance of one class, and a guard dissolved instead of tested

The last cycle the cap allows. **Zero must-fix from either reviewer**, and the
findings that survived refereeing were four should-fix and five consider — of
which the two that mattered were both about *evidence* rather than behaviour.

**The plan store's key stopped being a guard.** Codex reproduced a 32-bit `cksum`
collision between two Terraform roots, sharing one store and applying a plan from
the wrong directory at exit 0 — the same 🔴 the directory keying exists to
prevent, reached the other way. Independently, `oss-reviewer` found that the
previous cycle's fix for that guard (validating the key) **survived mutation**:
deleting the line left 88/88 green, and with `cksum` off `PATH` the original 🔴
reproduced end to end. Two reviewers, two routes, one line.

The fix was neither a bigger guard nor a test for it: **key on the hasher already
resolved and `die`-checked fifteen lines above.** One validated tool instead of
two removes the collision domain, the `cksum` dependency, and the guard that had
no covering case, all at once — and the validation left behind is now traceably
masked by a later refusal (measured: with `awk` absent and the check neutralised,
the launcher still refuses, at the digest). *A guard nothing can test is often a
guard that should not need to exist*, and the third attempt at covering it would
have been the wrong move.

**The suite's own hygiene fix was undone by the fix that shipped with it.** Cycle
2 scrubbed `TF_CLI_ARGS*` inside the test harness's `run()` — and in the same
commit added a scenario that builds its own `env` line, bypassing it. With
`TF_CLI_ARGS_plan` exported, the `tf-apply` suite **printed 85 passed, 3 failed**
on a developer's machine while CI stayed green — the `stat -f '%OLp'` failure of
attempt 3 in mirror image. Past tense on purpose: the condition no longer
produces it, and the figure was over an 88-case suite that is no longer 88. (The
first version of this sentence said `make harness` *is* 85/3, which no command
prints — `make harness` runs six suites and never sums them.) This is the fifth cycle this one class has appeared
in. It is now unset **once, in the suite**, where a new scenario cannot forget
it: the fix belonged to the file, not to the function, and a per-call-site fix
for a per-process problem is what kept it alive.

Everything else was prose and config following the code:

- **The documented command could not run.** `.claude/bin/tf-apply plan` is
  repo-root-relative, the launcher plans in its own working directory, and
  § Infrastructure puts the config in `terraform/` — where that path does not
  resolve. Cycle 2 made the printed `run` command absolute for exactly this
  reason and did not bring along the two places carrying `plan`. Worse silently:
  both allowlists granted only the form that fails, so every real `plan` prompted
  while `AGENTS.md` said it did not — fail-closed, and a false claim about a
  guard's effect.
- **Advice that could not be followed.** The `-state` refusal ended "or use
  `-chdir`". Measured: `terraform plan -chdir=.` exits 1 with *"flag provided but
  not defined: -chdir"* — it is a global option, and every caller argument here
  lands after the subcommand. It would also move the directory the store is keyed
  on, so the advice was wrong twice.
- **"Most are inert on a saved-plan apply"** was never measured. It is now:
  Terraform 1.15.5 applies a saved plan carrying `-refresh=false`, `-target`,
  `-replace`, `-destroy` or `-lock=false` without complaint, so *nothing*
  downstream catches an injected flag. The measurement makes the refusal's case
  stronger than the sentence that guessed at it.
- **`run` read one token of a string the dialog shows whole.** `ARG="${1:-}"`
  with no `$#` check, so `run sha256:<D> -target=module.x` applied. Inert in
  Terraform's hands — it drops `-target` on a saved plan too — but the gap
  between the approved string and the executed one is the one thing this file
  exists to close, so it is closed rather than excused.

**Rejected, with the measurement:** an unconditional `chmod 700` on a
pre-existing `TF_APPLY_DIR` (no exposure to fix — every plan file is 600 on every
path, and chmodding a directory the user chose for their own reasons is a real
cost); a `SIGPIPE` risk in `check`'s `terraform version | head -1` (**overturned — it
was later reproduced in the wild**; the reasoning as written was: the shape
reproduces with a slow writer, but `terraform version` is 192 bytes over five
lines — smaller than any pipe buffer on any platform, so the writer never blocks
and never reaches the `write` that would take the signal; 0 in 8 runs. Why that
is the wrong mechanism is below); and a concern of the
referee's own, that `git rev-parse --show-toplevel` might return a logical path
where the store returns a physical one (it does not — git resolves symlinks,
measured).

**The residual, because the cap is spent.** These fixes are the third cycle's
own, so they are unreviewed by anything but the referee and the suite. Named in
the PR's `## Limitations` rather than left for a reader to infer from the commit
order.

## The blocker refused the pipeline, and the first fix opened a hole

`git -c <key>=<value>` before a subcommand is git config. The blocker scanned
**every** token for `-c`, so it read the `-c` in `git switch -c <branch>` as a
config key and denied it — while pipeline step 1 opens with "Always branch."

The shape mattered more than the bug. `git checkout -b` uses a different letter
and worked, so an agent hits the wall once, learns a synonym and moves on:
nothing is reported, the guard looks effective, and what it taught was a
rewording. That is § Hooks on guards firing on prose, arriving from the other
side — the cost is not a false positive anyone escalates, it is a rule quietly
routed around.

**The first fix exempted everything after the subcommand, and that was false.**
Three escapes were reproduced against it, all executing:

```
git clone -c protocol.ext.allow=always "ext::sh -c <script>" dst
git clone -c core.sshCommand=<script> ssh://git@127.0.0.1/x/y dst
git --attr-source HEAD -c "alias.pwn=!touch <path>" pwn
```

`git clone -c` **is** git config — applied per git-clone(1) "immediately after
the repository is initialized, but before the remote history is fetched", early
enough for `core.sshCommand`, `alias.*` and `protocol.ext.allow` to run a
command. And `--attr-source` was missing from the table of global options taking
a separate value, so its value was misread as the subcommand and the scan window
collapsed to nothing.

The second fix named the exempt side — `SUB_C_IS_ARGUMENT = {switch, branch,
commit}` — and claimed that a subcommand nobody thought of was therefore scanned
by default and that the misidentification now failed closed. **Both halves of
that sentence were false**, and the next cycle measured it:

```bash
git help -a | awk '/^   [a-z]/{print $1}' | while read -r c; do
  git "$c" -h 2>&1 | grep -qE '^ +-c(,| )' && echo "$c"
done
```

names thirteen subcommands on git 2.50.1 - `am annotate blame branch clone
commit diff-tree grep help ls-files shortlog stripspace switch` - and
`log`/`show`/`diff` take `-c` for combined diffs without documenting it, so the
population is sixteen. Feeding each of the sixteen to the previous guard refuses
thirteen; `clone` is a correct refusal, so **twelve** ordinary commands were
wrongly refused, and `git log -c`, `git show -c` and `git diff -c` sit under
prefixes `.claude/settings.json` auto-approves - the friction landing exactly
where the agent is told not to expect any: the same rewording dynamic, arriving
on a different letter.

It also **failed open**, which is the part the sentence got backwards. A global
option missing from the separate-value table has its value read as the
subcommand, and an attacker picks that value — so it can be made to land in the
exempt set:

```
git --shallow-file switch clone -c protocol.ext.allow=always ext::<script> dst
```

git eats `switch` as the option value, so its real subcommand is `clone` and the
config applies; the guard read `switch` as the subcommand and stopped scanning.
Reproduced executing. Naming the exempt side is what turned a missing table
entry from a mis-scan into a bypass.

What replaced it states the **config** side instead, which is one entry and
measurable: `SUB_C_IS_CONFIG = {clone}`. Of the thirteen, only `clone` means
config. `--shallow-file` joined the table in the same pass, but the point is
that it no longer has to be complete for the guard to fail closed.

The lesson is not "prefer allowlists" — both versions were allowlists. It is
that **an allowlist has a safe side, and which side you enumerate decides the
failure direction.** Enumerate the side whose members are dangerous, never the
side whose members are exempt.

The suite carries both directions, because a fix for a false positive is exactly
where a false negative gets introduced — that has now happened twice here, once
in each direction.

## A suite that asserts shape needs the shape to be small, not the list to be long

The workflow assertion suite was rewritten once already, after 28
presence-of-string checks reported 28/28 on six workflows that each broke an
invariant they claimed to hold. The rewrite made them structural — parse the
YAML, resolve guards on the job that carries the credential, check step order —
and a fourth review cycle still landed **sixteen** one-line mutations of the
workflow that it scored green on. Four shapes, and each one is the same mistake:

| Mutation | Why it passed |
| -------- | ------------- |
| `env git push origin HEAD:refs/heads/main` beside the legitimate push | the push collector was anchored on `toks[0] == "git"`, so a wrapped push never entered the list every refspec assertion hangs off — while the legitimate push kept that list non-empty |
| `gh pr merge --admin`, `gh api --method PUT .../contents/x -f branch=main`, `gh api graphql` with a `createRef` mutation | one regex refused the refs API. `contents: write` also grants the Contents API, the merges API, tags, releases and GraphQL |
| `- uses: some/action@<sha>` added to the write job | scored **72/70** — it gained two passes for being SHA-pinned, while putting third-party code in the job holding the push token |
| a second `git apply --cached` in the step that builds the commit | it *is* `--cached`, it is not `checkout-index`, and the order check is step-granular, so nothing noticed the index gaining paths after the boundary read it |

The fix is not sixteen more assertions. Three of those four are enumeration
problems — the same one `.github/agent-write-boundary` refuses to take on — and
the answer is the same: **allowlist what the job needs.** Two actions, two `gh`
subcommands, no wrapper, no shell indirection, and nothing writing the index
after the boundary. Four positive constraints replace an open-ended list of
routes.

Refusing indirection is also what made the first row cheap. The obvious fix was
to resolve wrappers the way `command_at()` in the blocker does — but the blocker
has to, because it judges commands a human typed. A suite judges a file under
review, and a file can simply be **required** to write its commands plainly. The
mutation then fails on the construct rather than on where the construct led.

One assertion in this pass was itself written wrong in the same style it was
fixing: `"GH_REPO" in scope_text(...)` is a substring test, and `GH_REPO_UNUSED:
x` satisfied it while setting nothing. Caught by mutating the assertion rather
than the code it guards, which is the only thing that finds this class.

## The job that reports failures could not report anything

`gh` resolves the repository from a git remote. The reporting job has no
checkout — deliberately, it holds `issues: write` and must hold nothing else —
and `GITHUB_REPOSITORY`, which Actions sets for every job, is **not** a variable
`gh` reads. So every command in it exited on `not a git repository`: the one job
whose whole purpose is making a failure visible failed itself, on every run, in
every project.

Nothing caught it because nothing had ever run, and the two guard suites both
asserted the job's *permissions* rather than whether its commands could work.
`GH_REPO` is one line; the assertion that any job running `gh` without a
checkout sets it is the durable half.

The general shape is worth keeping: **a guard reviewed only for what it forbids
is not reviewed.** Every check in these suites was about denying something, and
the failure was a job that denied correctly and did nothing.

## Both fixes solved the instance at the granularity the instance was found at

Cycle 4 closed sixteen mutations of the workflow. Cycle 5 reopened two of them
with one line each, and the shape is the same both times: the fix was written at
the granularity of the example, not of the property.

| Cycle 4 fix | What reopened it |
| ----------- | ---------------- |
| enumerate the wrapper binaries — `env`, `sh -c`, `xargs`, an absolute path | `G=git; $G push origin HEAD:refs/heads/main`. A variable is not a wrapper, and the literal `git` never appears in command position, so the push never entered the list every refspec assertion hangs off. `g"h" pr merge` does it with a quote instead |
| compare step indices: no index write after the boundary step | a second `git apply --cached` appended to the boundary step **itself**. Both indices are that step, `3 <= 3` holds, and it scored **77/0** — a pass MORE than clean, because the extra apply also satisfied the every-apply-is-cached loop |

The property in each case is one level below where the fix was written: the
command *word*, not the command's wrapper; the *line*, not the step. Writing the
check at the property's granularity closes the class and is no bigger:

- each `run:` line is lexed, split on the shell operators, and the command word
  of each segment must be in a small allowlist. shlex normalises `g"h"` to
  `gh`, and `$G` is a word no allowlist contains.
- index writes and boundary reads are numbered by line across the whole job.

It also fixed a false positive the enumeration had introduced. Testing *every
token* rather than the command word refused `echo Built from the verified tree
in record time` for containing `time`, and `command -v gh` for containing
`command` — the guard-fires-on-prose failure `docs/guards.md` § Why the hooks are
few and tokenised names, in the
suite written to enforce it.

Two smaller things came from the same pass. `container:`, `services:` and a
job-level `defaults: run: shell: python` were unasserted, and any of the three
puts code the maintainer does not control, or a language the suite cannot read,
into the job holding the write token. And credential *identity* had been fixed
for the action input `github_token` only, leaving `GH_TOKEN: ${{ secrets.AGENT_PAT }}`
on the step that runs `gh pr create` — the same defect one key away, which is
what a fix written for one occurrence looks like.

## The instrument was measured over a narrower population than the sentence it supports

`.claude/bin/allowlist-reach` answers "which command-executing forms does the
allowlist auto-approve", and AGENTS.md § Hooks sets the guard's completeness
target by that answer. Its table held fourteen **git** forms and nothing else,
while `.claude/settings.json` also auto-approves `rg`, `gh` and four `terraform`
subcommands. So it reported `2 of 14` and the sentence read as though it covered
the allowlist.

It does not. `rg --pre <script> <pattern> <file>` executes the script once per
file searched, `--hostname-bin` likewise, and `Bash(rg:*)` auto-approves both —
inside the mandatory surface, not defence in depth. Reproduced executing on
ripgrep 14.1.1. The guard had no `rg` branch at all: its command-executing-option
logic sat behind `if word != "git": continue`.

The table now probes seventeen forms across git, ripgrep and `gh`, and reports
`4 of 17`. `terraform plan` is named as a gap rather than added as a row: it
executes programs through a `data "external"` block in the working directory
rather than through a flag, § Infrastructure requires running plan, and a guard
cannot separate the two.

The general lesson is the one AGENTS.md § Conventions already states and this
repo keeps paying for: **name the population a number was measured over.** The
figure was correct about git and wrong about the claim it was cited for, and
nothing in "2 of 14" said which.

## A figure copied into three files was wrong in all three

Cycle 4 corrected two false measured claims and introduced a third. The count of
ordinary commands the old guard refused appears in the guard, in its suite, and
in this file — as **eight**, **ten** and **ten**. Measured by running the
previous guard against each of the sixteen subcommands that accept `-c` on git
2.50.1: thirteen refused, `clone` correctly, so **twelve**. None of the three
figures matched any population; they were counted by eye off a subcommand list
rather than by running the thing being described.

The provenance command quoted beside them did not run either. `for c in $(git
help -a); do git $c -h | …; done` iterates the prose words of the help header and
prints `git: 'See' is not a git command`. The figure it was offered as evidence
for was right; the command was not the way anyone got it.

Two rules came out of it, both cheap:

- **Run the command you are about to quote, in the state you are quoting it
  from.** A provenance command that does not run is worse than none: it looks
  checkable and is not.
- **A measured figure lives in one place.** The other two now point at it.
  AGENTS.md § Conventions already says a comment pointing at a named constant
  cannot drift while a paraphrase does; a number is the same thing. The guard's
  copy is a pointer now also because its comment sits inside a single-quoted
  shell string, and the corrected command contains apostrophes.

## A syntax error in a hook locks out every tool that could fix it

Reached while writing the fix above. The blocker embeds its Python inside a
single-quoted shell string, so one apostrophe in a comment ends the string and
the script stops parsing. The hook is registered on `Bash|Edit|Write`, so all
three then fail — including the edit that would repair the file. Recovery needed
a human running `git checkout` outside the agent.

`docs/guards.md` documents a fail-open path for a crash *inside* the Python. A
syntax error in the shell around it has the opposite mode: it fails closed, on
everything, until someone outside intervenes. `make harness` now runs `bash -n`
over both hooks, so the harness that tests them refuses to call them well-formed
when they are not. Writing a hook through a temp file checked with `bash -n`
before it is moved into place is the other half, and that one is a habit rather
than a mechanism.

## Three checks, three parsers, and the two weaker ones each had a hole

Cycle 5 replaced a text match with a lexer and closed two mutations. Cycle 6
found that the lexer had been wired into **one** of the three checks in that
section, and the other two kept their old readers:

| Check | What it parsed with | What walked through |
| ----- | ------------------- | ------------------- |
| command allowlist | `command_words()` — shlex, split on operators, substitutions resolved | nothing |
| the push refspec rules | a second raw `shlex.split` of the line | `echo $(git push origin $COMMIT:refs/heads/main)` — a plain `echo` to this reader, an allowlisted `git` to the one above. **143/0**, two passes more than clean |
| index writes before the boundary | a raw regex, `git\s+(?:apply\|read-tree\|…)` | `git -c core.fileMode=false apply --cached .agent/second.patch` — the regex needs the words adjacent. **151/0** |

The comment above the push parser already named the failure — *"enumerating
ways to move a ref loses the same way the denylist of protected paths lost"* —
and the code under it enumerated exactly one way. `git send-pack
"$(git remote get-url origin)" HEAD:refs/heads/main` scored **142/0**, and
`git rm --cached -r --ignore-unmatch .github` after the boundary read scored
**142/0** while deleting the CI gate from the tree about to be pushed.

The URL in that first form is load-bearing and was got wrong once here.
`git send-pack origin …` **fails** — *"fatal: 'origin' does not appear to be a
git repository"* — because `send-pack` is plumbing and does not read the remote
nicknames. With the URL resolved it moves the ref, verified on git 2.50.1
against a scratch bare repo, and `actions/checkout` leaves the job token in
`.git/config` as an extraheader, so the transport is authenticated. A suite
result is not an exploit until the command it let through actually runs.

Two changes, and the second is what makes the first finite:

- **one parse feeds all three checks.** Two readers of the same line that
  disagree are a hole in themselves, independent of what either one misses.
- **git subcommands are allowlisted**, the way `gh` subcommands already were:
  `apply`, `commit-tree`, `diff-index`, `hash-object`, `push`, `read-tree`,
  `write-tree`. With that set closed, the index-ordering check is complete
  rather than hopeful — of the seven, only two write an index.

The lesson is not "we missed `send-pack`". It is that **`gh` had been given an
allowlist in cycle 4 and `git` had not**, in the same function, and nothing
noticed for two cycles because the checks that were weaker were also the ones
nobody re-read after the strong one was written.

### The mutation harness reported five greens against the wrong tree

Every mutation above was first run through a harness that copied the workflow
into a scratch directory and invoked `bash <suite> <that directory>`. All five
came back **141/0**, including `curl` and a bare `git push origin
HEAD:refs/heads/main` that the suite demonstrably catches. The suite takes no
argument: its line 22 is

```bash
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
```

so it had been re-reading the real repository each time and `sys.argv[1]` was
ignored. Copying the suite itself into the scratch tree fixed it.

What caught this was the **positive controls** — mutations that must fail. A
harness with only negative cases is indistinguishable from a broken one, which
is the fail-open shape AGENTS.md § Setup describes for the guards themselves.
Two of them in every mutation run since.

## A required check that is green because it ran nothing

`gate.yml` asks `make gate-ready` and **skips** `make all` when the gate still
holds placeholders, reporting success. That is deliberate: a permanently red
check is one people learn to scroll past (§ Gate). It is also what made one
sentence in § Autonomous agent false in exactly the projects least equipped to
notice it: *"the bot does not run `make all`, `gate.yml` on the pull request is
the run of record"*.

The asymmetry is the point. A human author knows their own gate is unfilled. A
bot pull request arrives at a reviewer with a green required check that ran no
test and no coverage, and nothing anywhere says so — in a lane whose contract
already leaves the production-diff and coverage obligations to that reviewer.

So the lane refuses to start when `make gate-ready` fails, **before the model
is invoked**, and says which targets are still placeholders. A project that has
filled in `.github/agent-allowed-paths` but not the `Makefile` spends nothing
finding out. The consequence worth stating: **this skeleton cannot run its own
agent lane**, because its own gate is placeholders by design.

Rejected: warning instead of refusing. The warning lands in the same job
summary nobody reads, and the pull request still carries the green check.

## The guard blocked the manual's own example

`rg --pre <script>` executes that script, `Bash(rg:*)` auto-approves every form
of `rg`, and cycle 5 added a branch that blocked `--pre` and `--hostname-bin`
anywhere in the command. It scanned every token, so it also blocked:

```
rg -- --pre file.txt
rg -e --pre file.txt
```

Both are literal searches that execute nothing, and the ripgrep manual names
these two as *the* way to search for a pattern beginning with a dash. Verified
matching on ripgrep 14.1.1. The guard then blocked the command written to
verify it, mid-review — the guard-fires-on-prose failure `docs/guards.md` § Why
the hooks are few and tokenised describes, arrived at from the inside.

The fix reads operands: stop at `--`, and skip what an option consumes. The
value-taking set is measured rather than remembered, because over-listing it
would skip a real `--pre`:

```
rg --help | grep -oE "^    (-[A-Za-z] [A-Z_]+, )?--[a-z-]+=[A-Z]"
```

14 short and 35 long, on 14.1.1.

What cycle 5 shipped was three blocking cases and three allowing cases, and the
three allowing cases were all *ordinary* searches. None of them put the flag in
a value position, which is the only place the difference lives. **An allow case
that does not sit next to the block case tests nothing** — the two-input rule in
§ Review cycle asks for the input that must remain allowed, not merely for an
input that is allowed.

## The guard stage was identified by the filename it mentions, not by what runs it

The boundary invocation is a two-stage pipe, and the suite parsed it properly:
the enumeration stage is checked for its command word (`git diff-index`), for
four required flags, and for nothing following `HEAD`. The guard stage was
checked for **containing** two path strings and for nothing coming from
`.agent/`. Its first word was never looked at.

| Guard stage | Suite | Effect |
| ----------- | ----- | ------ |
| `bash .github/agent-write-boundary .github/agent-allowed-paths` | 152/0 | the guard runs |
| `echo .github/agent-write-boundary .github/agent-allowed-paths` | **152/0** | exits 0, ignores stdin, guard never runs |
| `cat …` | **152/0** | the same |

Identical to clean, and this suite's own header lists *"replacing the
write-boundary step with an `echo`"* among the six mutations the 28-check
version scored 28/28 on and that the rewrite exists to catch. It had been
caught for one stage of the pipe and not the other, in adjacent lines.

## A deny core nothing could test

`agent-write-boundary.test.sh` ran its deny-core cases under the allowlist
`src/ tests/ docs/`. Under that allowlist `Makefile`, `AGENTS.md`,
`.gitattributes` and `.github/workflows/gate.yml` are refused **as not in the
allowlist**, whether or not a deny core exists. Seven assertions that could not
fail:

| Mutation to the boundary | Suite before | Suite now |
| ------------------------ | ------------ | --------- |
| `DENY_CORE=("__never__")` — the whole root tier gone | 32/0 | 40/3 |
| `.githooks` and `.codex` deleted from `DENY_ANYWHERE` | 32/0 | 42/1 each |
| `.gitattributes` deleted | 32/0 | 38/5 |

`.githooks` and `.codex` had **zero** occurrences in the test file. `.githooks/`
is the only guard layer AGENTS.md § Hooks says covers every client, and it was
protected by an untested list entry.

The deny core exists precisely so a careless allowlist cannot grant these, so
**the only test of it that can fail is one run against an allowlist that grants
it**. The suite already had exactly one case in that shape, for `.github/`; it
now has one per entry, plus the must-remain-allowed `src/Makefile` under an
allowlist granting `src/`, because tier one is root-anchored on purpose.

The general form, and it is the same as the mutation-harness lesson above: **an
assertion is only worth its line if some reachable state makes it fail.** Adding
a case is cheap; checking that the case can fail is the part that gets skipped.

## Model-authored data was one command word away from being model-authored code

`.agent/` is uploaded wholesale and downloaded into the write job's workspace.
Two legitimate consumers read from it — `git apply` takes the patch, `gh pr
create --body-file` takes the body — and the suite checked provenance on the
boundary invocation line only. Elsewhere in the job:

| Inserted into `publish` | Suite |
| ----------------------- | ----- |
| `bash .agent/setup.sh` | **153/0** — model-authored code, in the job holding `contents: write` |
| `cat .agent/extra >> "$GITHUB_ENV"` | **153/0** — model-authored environment injection |

Neither is in the file today; the gap was in the assertion. The rule is now the
one sentence that was already true and unenforced: a path under `.agent/` is
**data**, so it may be an argument to `git` or `gh` and never a program, a
shell, or the input of anything else. The check reads the command word of the
segment the path appears in — the same parse every other check in this section
now shares — and refuses any word but those two.

## Every signal the guard trusted was one the guarded tool could write

`dangerous-actions-blocker.sh` refused `Edit`/`Write` on any file *named* like a
secret, at any path. AGENTS.md pipeline step 1 hands every lot's worktree a copy
of the gitignored env files and then requires giving each lot its own ports and
database — so the guard forbade what the pipeline mandates, and the Bash route is
closed too. Exempting the worktree took four attempts, and the first three were
escaped in review before they shipped:

| Version | What it trusted | What walked through |
| ------- | --------------- | ------------------- |
| lexical prefix on `worktrees/` | the path string | a directory symlink out of the worktree, and a leaf symlinked to the root file — `rc=0` on both |
| physical paths, `pwd -P` plus `-L` | the resolved parent | a hard link: same inode, no tell, `cp -l` plants one |
| the `.git` file's `gitdir:` line | a file inside the write boundary | one `Write` of `.git/gitdir` in an ordinary checkout, and the root file went from refused to allowed |
| git's own back-pointer | git, reading files under `.git` | the same forge, since every file git reads is one `Write` can author |

The pattern only became visible on the fourth pass: **a guard cannot establish
identity from data the tool it guards can write.** What holds now is a
conjunction of one thing the agent cannot choose — the project root's own path,
which step 1 fixes at `<repo>/worktrees/<name>` — with one it cannot forge: a
repository checkout's `.git` is a *directory*, and `Edit`/`Write` cannot replace
a directory with a file. Where neither holds (a project root that is not a repo
at all), `docs/guards.md` states the gap rather than implying it is covered.

Two smaller things came out of the same run. Case-folding the filename comparison
— on a case-insensitive clone `SECRETS.YML` opens the file `secrets.yml` names —
silently unprotected the one **mixed-case entry** in the list it compares
against, so the suite now asserts the *property* (every entry is lowercase) and
not only the entry that broke. And the fixture that proved the symlink escape
hard-linked its own root file, which raised that file's link count and made the
symlink case pass on the link check whatever the path check did: a `pwd -P` to
`pwd -L` regression scored green until the hard-link case was given a source file
of its own. Same lesson as the deny core above, in a new place — an assertion is
only worth its line if some reachable state makes it fail.

## The lane closes lots after all: ownership proves scope, and a human chose to accept that

The epic lane used to write `Refs`, never `Closes`, for every lot, and leave a
human to close each one after reading what landed. The reason was sound: no job
the lane runs can tell a complete lot from a partial one, and a `Closes` on a
partial lot shuts a live plan the moment the pull request merges (§ Land). A
single issue's pull request closed nothing either, unless the model's own body
happened to say so — and a model's `Closes #99` was posted live, closing an
issue nobody had decided to close.

Reversed by human decision on 2026-10-01, adopting the downstream-project's rule. The lane now
writes every closing line itself, from numbers (`docs/agent-loop.md` § Closing
the issue): `Closes #<n>` on a single issue's pull request; `Closes #n` for a
lot whose owned paths the patch touches; `Closes #<epic>` only when nothing the
epic lists is left open as the body is composed. The model's closing keywords
are rewritten to `refs`, entity and markup separators included.

**What it costs, stated:** ownership proves scope, not completion. A builder
that edited one path of a five-path brief closes its lot. Nothing in the lane
can tell, and the issue closes on merge without a human having closed it.

**What bounds it:** the merge is the human's, and every `Closes` acts only
through it, so reading the lane's block is part of deciding the merge; the rule
in § Land to reopen an issue closed wrongly still holds. A run whose model step did
not finish closes nothing and opens as a draft. Every doubt about the epic —
an unreadable task line, a foreign reference, a read GitHub refused — writes
`Refs` with its reason. And the lane's single-issue `Closes` rests on a
contract stated in `AGENTS.md` § Autonomous agent: an `agent:go` issue is one
pull request, and a plan spanning several is an epic.

Rejected: rewriting every closing verb unconditionally, which Codex offered as
the simpler option. It would mangle prose such as "this fixes the layout";
requiring a reference after the verb, across any separator GitHub renders as a
space, closes the demonstrated forms and keeps the prose.

## The lane dispatches its own gate instead of waiting for the approval click

A pull request opened with `GITHUB_TOKEN` gets its `pull_request` runs in an
approval-required state. Measured on a downstream-project pull request: the run sat at
`action_required`, and the pull request showed no check at all until somebody
clicked "Approve workflows to run". Here, `gate.yml` had never run on a bot
pull request without that click — so the sentence `AGENTS.md` carried, that
`gate.yml` on the pull request is the run of record, described a run that did
not start on its own.

Decided by a human on 2026-10-01, adopting the downstream-project's design: a `checks` job holding
only `actions: write` dispatches `gate.yml` on the branch `publish` pushed — a
`workflow_dispatch` from `GITHUB_TOKEN` always creates a run. Three
measurements in the downstream-project shaped it (`docs/agent-loop.md` has the detail):

- **A bare `if:` never ran it.** The implicit `success()` reads every upstream
  job, and two implementers are skipped on every run (seen on a downstream-project run).
  The condition carries `!cancelled()`.
- **A dispatched suite never enters the pull request's status-check rollup**
  (seen on a downstream-project pull request). So the dispatched run posts its verdict as a commit status,
  `gate (dispatched)`, from two jobs holding only `statuses: write`. That a
  status shows there is GitHub's documented behaviour, not yet observed.
- **The gate runs after `publish`**, so a failure is visible, not prevented:
  a downstream-project lane pull request opened with its lint job red.

**What it costs, stated:** model-written code now runs in CI with no human
having looked at it. What bounds it: no `gate.yml` job references a secret,
every checkout persists no credential so a test cannot read the run's read
token out of `.git/config`, every action is pinned to a commit SHA, the
workflow file and the root `Makefile` cannot be changed by the lane's patch,
and the only write permission sits on jobs that check nothing out. The
dispatched run tests the branch head, not the merge with the latest default
branch.

Rejected: a `concurrency:` group on `gate.yml`. A group keeps at most one
pending run and cancels the rest whatever `cancel-in-progress` says, so pushes
to the default branch landing during a run would lose their gate.

## Porting the skeleton: one marked block, not a second file

Adopting or updating the skeleton in a project meant hand-merging `AGENTS.md`:
skeleton rules and project values were one free text, with placeholders
interleaved through the pipeline, the gate, TDD and the review thresholds. The
`Makefile` had the same shape — the gate machinery beside the project's
commands.

The ask was to keep the skeleton's rules out of the project's `AGENTS.md`, in a
file still read at session start. Three ways were weighed against what each
agent actually loads, read from the vendors' docs on 2026-10-02:

- **An `@import` of a skeleton file** — Claude Code expands `@path` in
  `CLAUDE.md` and in `AGENTS.md`. Codex documents no import or include: it
  concatenates the `AGENTS.md` files from the git root down to the working
  directory, one per directory. Every other agents.md reader would see a line
  starting with `@` and nothing else. Rejected: the rules would reach one tool.
- **A per-machine install** — `~/.claude/rules/` and `~/.codex/AGENTS.md`,
  the way ECC installs. Rejected: it does not travel with the repository, so
  CI, the agent lane and every teammate who has not installed it lose the rules.
- **One `AGENTS.md`, two owners** — the skeleton's text between
  `<!-- skeleton:begin` and `<!-- skeleton:end` lines, every project value in
  § Project above them, and `.skeleton/sync` replacing only the block. Chosen:
  it is still the one file every reader loads natively.

The same split was applied to the `Makefile` — `skeleton.mk` holds `all`,
`gate-ready`, `doctor` and `harness`, the project's `Makefile` includes it — and
to the rest of the tree through `.skeleton/manifest`: **owned** files are
overwritten, **seeded** ones copied once. The workflows are seeded rather than
owned because each carries the project's toolchain block, which is the
remaining hand merge, stated in `AGENTS.md` § Port the skeleton into a project.

Codex challenged the plan (thread `01a0fc15-20a7-7bf1-bf0e-723e1860243b`). What
it changed: the sync refuses a dirty skeleton checkout, since the lock would
otherwise name a commit that did not produce the copied bytes; refuses a
target that is not a repository root; records each owned file's executable bit
beside its hash, since a hook without it does not run; deletes an owned file
the skeleton deleted, unless it was edited here; lists new files rather than
pointing at `git diff`, which does not show them; flags a `Makefile` lacking the
include; and `docs/decisions.md` became skeleton-owned, since the rules in the
block cite it and a seeded copy never receives the entries they cite.

What it raised and was not taken, with why:

- **Separate `init`, `migrate` and `update` commands.** One command covers all
  three; the one-time steps of a first sync — the old `Makefile`, a hand-merged
  copy of the rules — are printed by it and stated in `AGENTS.md`.
- **Staging in a temporary tree with rollback.** The target must start clean,
  so git is the rollback; a failure prints the command.
- **Workflows owned, with the toolchain moved to a project-owned composite
  action.** Right direction, and the remaining hand merge is exactly there; it
  rewrites the workflows the lane's structural suite asserts on, which is its
  own change.
- **Flagging extra files inside an owned directory.** A project adding its own
  skill or hook beside the skeleton's is legitimate.
- **A missing lock treated as drift.** A template copy has none until its first
  sync, and `make harness` is green from the first copy; deleting the lock is a
  visible diff, and the lane's write boundary refuses `.skeleton/`.

`skeleton.mk` and `.skeleton/` joined the write boundary's root-only tier in the
same change: splitting the `all` recipe out of `Makefile` would otherwise have
moved it out of the deny core.

**What this does not fix:** the block is still one file, read whole. Codex stops
loading instructions at `project_doc_max_bytes`, 32 KiB by default per its docs,
and this `AGENTS.md` is far past that (`wc -c AGENTS.md`), so Codex reads § Project
and the start of the block, not the rest. § Project sits above the block for
that reason. Bringing the block under the limit is separate work.

The diff then went through `full-review` — door two, a new public interface —
for the full three cycles, the Claude side on Opus. Every finding was confirmed
and fixed with a test that failed first; none was refuted outright (the second cycle's were checked by those failing tests rather than cross-challenged). They share one
class: **the sync's writes and deletions were bounded by the shape of a path,
not by where it resolves.** In turn: a symlinked owned directory wrote into the
user's `~/.claude`; an ignored destination was copied and never committed; a
lock entry `../x` or `.git/HEAD` was deleted outside git's reach; a missing
`shasum` wrote empty stamps that matched each other, disabling `--check`; and,
introduced by a fix in the second cycle, a dangling symlink at an absent seeded
path was written through, because the preflight and the copy decided "absent"
with two different tests. What closed the class rather than the instance: one
predicate for "already there", asked by both; deletion only of a file git
tracks; and a refusal before the first write instead of a check beside each one.

The third cycle's two findings — that dangling link, and the preflight checking
seeded files that an owned pattern also matched — were raised by both
reviewers independently and fixed after the cap, so **no reviewer has read
those last fixes**; the pull request carries that as a limitation.

## Porting the downstream-project's harness: parity, with the skeleton ahead where it already was

Issue #44 brought the skeleton level with the downstream downstream-project's harness,
in two passes: every process and guard improvement
the downstream-project had proved since the last port, generically — no Go, Postgres, tenants or
product paths. It went in lots: hardening (the blocker's abbreviations,
allowlist-reach's exact rules, the apostrophe in docs-check, the hooks'
executable bit), the secret-dump guard, the lane, the append-only migration
directories, the lot worktree tool, and the repository checks. The two late
downstream-project commits joined the lane lot: Sonnet builds and Opus reviews and
integrates, and the GitHub App token.

**Where the skeleton was already ahead, it stayed ahead**: each lot ported a
delta into the skeleton's file, never the downstream-project's file over it — the OpenRouter
review, the write boundary and its fold, gate readiness, the token pick, the
blocker's `git -c` handling, `gate.yml` without a concurrency group, and no
database in the implementers.

**Not ported: the downstream-project's auto-format hook.** A formatter hook was removed
for resolving the formatter from `PATH` (`docs/guards.md` § Why the hooks are
few and tokenised), and the rule that a hook
earns its place by blocking or deciding something has not changed.

Codex challenged the plan. Rejected, with why:

- **"Defer the lot tool and the migration check."** The goal was parity with
  the downstream-project; both shipped with their contract fixed in the lot brief, and the
  migration check is inert until a directory is listed.
- **"The secret guard will be inert in synced projects, since
  `.claude/settings.json` is seeded."** True, and kept: the guard ships, and
  `make doctor` fails until the settings register it, so the inert state is
  visible rather than silent.

Taken: one lane lot instead of three; the resync starting a `gate.yml` that
exists in the project, which the App token later replaced with a push that
fires the pull request's own run; and the hooks' wiring check kept in
`make doctor` rather than moved into the harness (the entry on the downstream-project's history,
below, says why).

## The lane's guards come from the commit the patch is built on

`publish` used to run the write boundary, and read its allowlist and names
file, from the checkout at the event's commit. Once `publish` builds the commit
on the default branch as it stands at publish, that checkout is older than the
tree the guards are judging: a boundary, allowlist, names file or migration list
tightened on the default branch while the model ran would not apply to a commit
built on that very branch, and the older, looser copy would pass it.

So every guard and the data it reads is taken from `PARENT` — the commit the
patch is built on — as blobs into `$RUNNER_TEMP/guards`, each data file beside
the script that reads it, and a guard missing from `PARENT` refuses. The
tripwire and the commit diff against the same `PARENT`. The cost, stated in
`AGENTS.md` § The write boundary: the default branch must carry every guard
file, or every publish refuses.

## The lane pushes as a GitHub App, and the dispatched gate is gone

This supersedes *The lane dispatches its own gate instead of waiting for the
approval click*. That design worked around one fact — a pull request
`GITHUB_TOKEN` opens has its `pull_request` runs held for approval — by
dispatching `gate.yml` and posting its verdict as a commit status. It left two
things wrong: the held `pull_request` run stayed on the pull request, pending,
beside a status nobody had yet seen render there; and a push by `GITHUB_TOKEN`
starts no workflow at all, so a branch kept current by the lane could never
start its own checks.

Ported from the downstream-project: `publish` and the new resync push, and `publish`
opens the pull request, with a GitHub App installation token. A pull request an
App opens gets `gate.yml`'s ordinary `pull_request` run, and an App's push fires
`synchronize`. The `checks` job, the two status jobs and `gate.yml`'s
`workflow_dispatch` went; `verify-ci`, holding only `actions: read`, watches the
run start and `report` says whether it did.

**What bounds it.** `publish` mints the token after every guard has passed, for
this repository only, with contents and pull-requests write, and hands it to
the push and `gh pr create` alone; the body is neutralised in a step before the
token exists. The resync's token adds workflows write, bounded by refusing any
merge whose `.github/` differs from the default branch's. The key is a secret of
the `agent-lane` environment, whose deployment branches are the default branch
alone, and only those two jobs name it: as a repository secret, any
same-repository branch's workflow could read a key that mints tokens on every
repository the App is installed on. The App token carries no `workflows`
permission in `publish`, which is why `publish` builds on the current default
branch: a downstream-project run built and reviewed a whole epic on the event's
commit and lost it at the push, the default branch having changed a workflow
file meanwhile.

**Added over the downstream-project: the check before any model.** A missing variable or
environment would otherwise fail at the mint, after the model had been paid
for. So `route`'s readiness refuses first when `AGENT_APP_CLIENT_ID` is empty,
or the environment is missing, or its policy admits anything but the default
branch alone. The first version checked only the policy's mode, *selected
branches*; a review showed that `agent/*` in that list would let a lane
branch's workflow reach the key while the check passed, so it now reads the
branch policies and requires exactly one, naming the default branch. Whether
`route`'s token can read the environment on a private repository is not
verified; when it cannot, the run goes ahead and `report` says what was not
checked.

## The secret-dump guard's review: each cycle's fixes were the next cycle's findings

The assembled diff went through three review cycles, and the secret-dump
guard's findings in the second were regressions in the first cycle's own
fixes, each of the same shape — a narrowing that was right for the case in hand
and wrong for a neighbour:

- **Text slots hid taint.** Making a `gh` title or body and a `codex-run`
  prompt text, the way jq's program already was, was right for the prose; but
  the substitution inside a slot was checked with no knowledge of the
  variables the rest of the command set, so a `--body` holding `$(cat $F)`,
  with `F` assigned a credential path earlier, passed.
- **Text order is not execution order.** Reading `set -x` in order fixed a
  false refusal of a `source` followed by `set -x`, and opened a loop whose
  body sources the file and then turns tracing on, so its second pass is
  traced.
- **A narrowed deny list lost coverage.** Replacing `Read(//**/.env.*)` with
  six named forms, so committed templates stayed readable, left `.env.prod`,
  `.env.ci`, `.env.vault` and every other suffix readable by `Read` while the
  Bash guard refused them.

What closed them was the conservative direction rather than a finer rule: a
substitution inherits every variable the whole command marks or exports; under
any loop, function or trap word, a `set -x` anywhere counts from the start; and
the `.env.*` wildcard came back, templates Read-denied as an accepted cost. The
third cycle's findings — taint still read in text order under the fallback, an
`export` before its assignment, the timeout a long command can still reach —
are stated as bounds in `docs/secret-dump-guard.md` rather than fixed: the
script sits at the 800-line cap of `AGENTS.md` § Conventions (`wc -l
.claude/hooks/block-secret-dump.py`), and a fourth narrowing would have bought a
fourth regression.

## Two lessons from the downstream-project's history, ported generically

**"Hook bypass: an exact match let the abbreviation straight through"**, in
the downstream-project's words. git accepts any unambiguous abbreviation of a long option, so
`git commit --no-veri` skips the hooks exactly as `--no-verify` does —
re-measured here on git 2.50.1, with a pre-commit that exits 1 — and the
blocker's exact comparison passed it. It now matches every abbreviation from
`--no-` on, refuses `git am -n`, and skips the value of a free-text option so a
commit message reading `--no-verify` is not taken for the option.

**"The hooks can still be unwired by a checkout that predates the move"**, in
the downstream-project's words: a clone whose `core.hooksPath` does not point at `.githooks/` runs
no hook, and nothing says so. Two different failures sit there. A hook file
that lost its executable bit is skipped by Git in silence, and that is a fact
about the tree, so the harness checks it. Whether `core.hooksPath` is set is a
fact about one clone, and stays `make doctor`'s: `make harness` runs on a fresh
clone and in CI, where nothing has wired it, and would be red there for a
reason no commit can fix.

## `artifact-port`: the fidelity check that could not exist as specified

The ask was a skill that ports a Claude artifact into a project **at the pixel**,
with the real data wired in. Both halves were kept; the first draft's way of
proving it was wrong, and the correction came from outside.

### The premise that was false

The first design compared **computed styles** rather than pixels, on the argument
that a colour stays `#3B82F6` whatever the text, so the check survives real data.
Half of that is true. It collapses on geometry: a longer real string wraps, the
card grows, everything below it shifts — and `getBoundingClientRect` under real
data is exactly as content-dependent as a screenshot. Without geometry the style
diff does not prove the render, which had been the original objection to
style-only comparison in the first place.

`codex-run challenge` found it before any code existed. A four-voice council had
already endorsed the design — because it had accepted the same false premise
from the agent that convened it. **A council inherits the framing it is given**,
which is worth knowing about the instrument.

### What replaced it

Two proofs, separated. The wiring is proved by a tested mapper from the real API
to the view model; the visual fidelity is proved by rendering **the same
production component** once under the artifact's own data, where both sides carry
identical content and any remaining pixel is a defect. The integration keeps its
real data. Only the measurement uses a fixture.

That also dissolved the machinery the first design needed: `data-ap` anchors, a
computed-style comparator, a ±1px geometry contract, an exemptions file, and a
hand-written image diff. Prior-art research had found no tool that diffs computed
styles across two structurally different DOMs and recommended explicit anchors;
the challenge then broke anchors on third-party components that do not forward
props, `asChild`, fragments, portals, and virtualised lists, where "exactly once"
fails by construction. Nothing was adopted because nothing needed to be: the
remaining job is `toHaveScreenshot`.

### The trap that took three cycles

`toHaveScreenshot` compares a render against a **stored baseline**. Used to
compare two live renders — one test writing the reference from the artifact, the
next asserting the component against it — it puts two writers on one file, and
Playwright's refresh path then rebases the reference onto the component. Three
successive shapes, each breaking something the previous one held:

- **Shared name, both tests running.** `--update-snapshots` let the second test
  overwrite the artifact reference with the component's render.
- **Gate the first test behind an env flag.** Closed that, opened worse: the
  default is `updateSnapshots: 'missing'`, not `'none'`, so *whichever* test
  asserts against an absent snapshot creates it. With the first test skipped, the
  component became the reference — and nothing re-checked that the committed PNG
  still matched the artifact it came from.
- **First test every run, plus an existence guard on the second.** The control is
  the ordering; the guard covers the runs where ordering does not apply —
  `--grep`, a line-number run, `--last-failed`, a stray `test.only`.

### The class, and it is not about Playwright

Each correction **moved the control and left every danger paragraph describing
the previous design**. Twice the prose then claimed a silent green where the
measured behaviour was a loud red, and one of those sentences carried a
*"Measured, not assumed"* stamp — true of the shape it was written against, false
of the shape it ended up on. § Conventions already names this: a statistic true
of some population and not of the one the sentence is about. The stamp made it
worse, not better, because a reader who tests the sentence and finds it false
discounts the whole rule it decorates.

The question that resolves it is not "does the guard protect?" but **"what does
the first test write, and when"** — the control, not the guardrail. When a fix
relocates a control, every sentence justifying the old location is stale, and
nothing type-checks a sentence.

**Rejected, with the reason:** that retries make the first run silently green
(Playwright sets `shouldNotRetryTest` when it writes a missing snapshot, and the
dispatcher excludes the serial group — refuted twice, on source); and that the
degraded no-Playwright path was discovered too late (the prerequisites are read
before any promise — though the residual it pointed at was real, and missing
prerequisites became a §1 hard gap).

**The residual, because the cap is spent.** Three cycles ran. The third cycle's
own fixes — the prose corrections and a switch to named `node:` imports — are
reviewed by nothing but the referee and `make harness`. Named in the PR's
`## Limitations` rather than left to be inferred.

## The SIGPIPE that was rejected, then reproduced

`check`'s `terraform version | head -1` was raised as a SIGPIPE risk, measured,
and rejected. The entry above keeps that reasoning verbatim, because being
wrong in a checkable way is the useful part. It shipped, and it fires.

**The rejection argued the wrong mechanism.** It reasoned from pipe buffer
capacity: 192 bytes cannot fill a buffer, so the writer never blocks, so it
never reaches a `write` that takes the signal. Buffer capacity is irrelevant
here. `head -1` does not sit in the pipe waiting to be fed — it **exits**, and
its exit closes the read end. Every subsequent write to that pipe takes
`SIGPIPE` however few bytes it carries.

What decides whether it fires is *when* the second write happens. `terraform
version` prints the version immediately, performs a network checkpoint, and
only then writes its "out of date" notice — by which time `head` is long gone:

```bash
# a late second write, which is the shape terraform actually has
( set -uo pipefail; { echo a; echo b; sleep 0.3; echo c; } | head -1 >/dev/null; echo $? )   # 141
# the same bytes, written at once
( set -uo pipefail; printf 'a\nb\nc\n' | head -1 >/dev/null; echo $? )                      # 0
```

**`0 in 8 runs` sampled the wrong population.** Those runs used a terraform with
no pending upgrade, where the notice is never emitted at all — so the sample
contained none of the condition it was meant to falsify. § Conventions names
this directly: a figure true of some population and not of the one the sentence
is about. The number was honest and it measured nothing.

**The class, stated so it stays checkable:** any pipeline whose exit status is
consumed under `set -o pipefail` and whose consumer can exit before the producer
finishes — `head -n`, `grep -q`, `grep -m`, `read`, `sed -n '1q'`. Buffer size is
not part of it. Enumerated across `.claude/` and `.githooks/`, this was the only
site that both consumed the status and had an early-exiting consumer:
`codex-run`'s `| head -1` discards the status and tests the resulting value, and
`plan-challenge-gate.sh` sets no shell options at all, so pipefail never applies
there. A one-instance class, so it was closed rather than generalised.

**What it cost.** One advisory `·` line — the blast radius the original entry
named was right even though its mechanism was not. `make doctor` intermittently
reported terraform missing on a machine where it worked. The intermittency was
the real cost: the same command disagreed with itself between two runs minutes
apart, which is what sent somebody looking.

**The fix** captures the output whole and slices it with parameter expansion, so
no pipe exists to close. Both halves are pinned, each confirmed by mutating the
launcher and watching the suite go red: reverting to the original shape, wrapping
the pipe inside the substitution (the obvious wrong fix, which still prints the
right first line), dropping the slice, and dropping the `|| die`. That last one
is the inverse defect — `check` exits 0 on a broken terraform and `make doctor`
calls the toolchain present — and it had been live and unasserted until the
review's first cycle found it.

## The lane reviews, referees and gates before it opens a pull request

Ported from the downstream-project by this repo's issue #46 and PR #47. The lane used to open its pull
request first and then post two review comments on it, each one model in one
pass, neither gating anything; the gate ran only on the open pull request, so a
red one was visible rather than prevented — a downstream-project lane pull request opened
with its lint job failing. Now every finished run is reviewed by two model families,
cross-challenged, refereed and fixed for up to `AGENT_REVIEW_MAX_CYCLES`
cycles, and gated on the exact tree and parent `publish` will push; one push
and one synthesis comment follow, and the pull request opens ready only when
all of that completed (that section left `docs/agent-loop.md` with the lane; the last entry of this file says why).

**Why a dual review runs here with nobody asking.** Locally, `full-review` on
a change not built in lots comes through a door (`AGENTS.md` § full-review),
because a human's session pays for it in wall-clock. None of that holds in the
lane: the run is unattended, and its hours are spent before the pull request
exists, on runners; it is capped, by `AGENT_REVIEW_MAX_CYCLES` read at `route`
and by a time limit on every job; and it is measured, every step stamping its
tokens, wall time and cost from the execution file, never from the model, for
the synthesis footer to sum. It is the same reasoning that makes `full-review`
standing for anything built in lots.

**What was refused, so the arithmetic stays the one decided on**: fixing after
the pull request opens, which makes every cycle a push and a CI run; both
reviewers on every cycle rather than the review model alone after the first —
the downstream-project's human call on cost; and a referee deciding for itself whether another
cycle is owed. `.github/agent-review-cycle` decides that from the diff and a
class map — the local re-review rule mechanised — because a fixer grading its
own fix is the self-classification `AGENTS.md` § Review cycle refuses.

**What the port did not copy.** No Postgres service and no `pr-checks.yml`:
the final gate runs `gate.yml`'s commands, held equal to them by the
structural suite, on a toolchain block the project fills in. The referees'
and the final gate's toolchains are placeholders like the implementers', and
`route` refuses before any spend while they are — added over the downstream-project, as the
GitHub App check was, so a missing toolchain fails no paid-for run. The
OpenRouter request keeps this repo's timeout and sends no reasoning-effort
parameter, which the downstream-project raised for its own default model.

**Fixed here, and ahead of the downstream-project.** `final-verify` vouched only the newest
refereed candidate and failed when the vouch refused it, and the decision then
fell back to that same candidate by its referee's result alone, so a candidate
nothing had vouched for could be published ungated; the downstream-project's port had the
same defect. It now walks the candidates newest first, gates the newest one
vouched for, names the refused ones — which degrades the run — and falls back
to the implementer's patch when none is. The OpenRouter script follows no
redirect, since urllib re-sends a POST answered 301, 302 or 303 as a GET to
the new host with the `Authorization` header on it; and a usage figure the
provider omits or malforms is stamped `null`, unknown, where it read as 0.

**The assembled review found three composition defects**, each a seam that was
right on both sides and wrong where they met:

- **A refused resolution was chosen.** `final-verify-conflict` recorded a
  resolution its stamp refused as a failed gate, a failed gate on a resolution
  is still a resolution `agent-review-decide` takes, and the synthesis then
  chose it. It is now `refused`, a word the decision never takes: the candidate
  goes out on the commit it was built on, degraded, and the synthesis is told
  `final-verify`'s gate.
- **A skipped reviewer was counted.** The OpenRouter reviewer that skipped
  itself — no key, a context over its cap — exits 0, so its job succeeded, and
  `report` claimed an OpenRouter review that never ran. The decision now reads
  the `skipped` marker beside the job's success, and `report` words its comment
  from what ran on the published patch, never from the configuration.
- **An owned suite pinned a seeded file.** The class map is seeded, so a
  project is meant to tune it, yet two owned suites pinned its every line: the
  first project to tune it would have turned `make harness` red with an edit
  it was told to make. The suites now pin `agent-review-cycle.classes`, an
  owned copy of the shipped map, and check the project's own map for parsing
  only; in the skeleton, the copy must equal the seed.

The class they share: a value read by two owners with two meanings — a status
word, an exit code, a file's owner. Each side's suite passed, because each
tested its own reading.

## Porting the downstream-project's lane after its first live runs: a Linux harness, a timeout already wrong, and a closer that misread

Ported from three downstream-project commits (issue #50), each a
change the downstream-project made after review before publish first ran live there. Four
decisions in it cost something to learn.

**The guard suites run under Linux inside `make all`.** A downstream-project pull request passed
`make all` on macOS while the same tree's CI `harness` job failed on
`ubuntu-latest`: `/usr/bin/jq: Argument list too long`. A suite handed `jq` a
findings array larger than 128 KiB as one argument, and Linux caps a single
argv string at that size (`MAX_ARG_STRLEN`) where macOS caps only the argv as
a whole. The fix there fed the array through stdin; the gap it exposed is that
the gate authorising a commit ran the suites on a kernel CI does not, so the
class could return in any later suite and pass locally again. So `make all`
runs `harness-linux` where it ran `harness`, and the downstream-project proved it before adopting
it: with the old argument put back, `make harness` passed and the Linux run
failed, as CI had. Three choices here:

- **Native on a Linux host**, which the downstream-project does not do: the kernel the check
  exists for is already the host's, and every Linux caller here — `gate.yml`,
  the lane's final gate — is a CI runner where Docker would only add minutes.
- **Docker anywhere else, and a refusal without it.** A silent fallback to the
  native run would print a green `harness-linux` over exactly the check that
  did not run. `make harness` stays the native target, named in the refusal,
  for a machine without Docker, whose owner then knows which of the two ran.
- **The image ID, not the tag.** The tag defaults to the main repository's
  directory name, so every worktree of a clone shares one cached image, and a
  build of another worktree's Dockerfile could move it between this build and
  the run. The run takes the immutable ID `docker build --quiet` printed, and
  refuses when there is none. The default name is also folded to Docker's
  reference grammar; a directory such as `repo.` gave an invalid one.

**The final gate's harness limit was wrong on the day it shipped.** Review
before publish (#47) gave `final-verify`'s `make harness` steps 15 minutes; the
`make harness` job of #47's own gate run took 20m22s on a GitHub runner (run
37200912191), and #49's took 16m19s (run 37312428088). The first live run would
have timed out its gate and opened its pull request as a **Gate failed** draft.
The Codex challenge of this port's plan found it, not the downstream-project. That port
gave the steps 30, and the jobs 195 and 105 minutes, so the verdict still
recorded after a timed-out gate; later entries may have moved them since.

**The issue closer's composition defect, found by the assembled review.**
`close-done-issues` strips code spans before reading closing keywords, as
GitHub reads none inside code. It stripped them to a space, so `` Fixes `x` #3 ``
read as `Fixes #3`: a closer GitHub does not honour, and one the lane's
`neutralised()` correctly leaves alone because a code span stands between verb
and number. A model-written body could therefore close an issue on merge
through the workflow, with both sides correct alone — the neutraliser reading
GitHub's grammar, the closer stripping what GitHub ignores. A stripped
construct now leaves a word character, which no keyword can cross. The second
cycle then found the closer's emulation of Markdown list columns wrong both
ways — a heading ending a list left a code line read, nested items were
misread. Telling an indented code block from a list continuation needs a
Markdown parser, so **every line indented four columns or more is dropped**
instead. That misses a closer written as a nested list item's continuation,
and the miss is the safe direction: the issue stays open, as without the
workflow, where a misread one closes an issue nobody closed. The third cycle
found the same class in fences: a quoted fence at another depth closed one, a
fence in a list item went unseen, a backtick in an info string flipped which
side was read — each reading code as a closer. So the body is now cut at its
first fence marker, in any container: a human closer after a code block is
missed, the same safe direction. That last fix landed after the three-cycle
cap, checked by tests built from the reviewer's own inputs.

**The review model builds what owes a reproduction.** On a downstream-project issue the
dev model edited the code before writing a failing test and never wrote the
RED run, twice, and Collect refused both
after the model had been paid for. Whether a RED run is owed is already one
fact the lane reads off the human-written body, so that fact alone moves an
issue to the review model at `xhigh`, and an epic lot to `lot-builder-opus`.
The models stay variables, never literals, and the structural suite runs the
choosing step rather than reading its text.

**Not ported**: `make lot` migrating the database it clones — the skeleton has
no database, and a project does it in `LOT_HOOK_CREATE`.

## `.github/` joins the rows where full-review runs

The downstream-project's human set it on 2026-10-05: every lane pull request that day touched
`.github/` and was reviewed by one model alone, though `.github/` is where a
missed defect breaks the lane itself. Here the threshold table already opens
`full-review` on its `any` rows; `.github/` and the migration directories
`.github/agent-migrations` lists join them, and the Opus tier row with them.
The downstream-project narrowed its size rows to an offer in the same change; the skeleton keeps
its three doors (the human, the threshold, the agent's own judgement), which
already run on every row — the narrowing answered a cost the downstream-project measured, not a
rule a template should impose.

The same port raised the implementer's and the lot builders' turns from 80 to
150 (a downstream-project run stopped at 81 of 80 with its patch complete but no
RED run), and the epic sub-agent turns check from an upper bound to equality,
so a builder left at the old cap fails the suite rather than passing it.

## The lane's workflows are rendered at sync time, from one project file

The skeleton's earlier port (§ Porting the skeleton: one marked block, not a
second file) left one hand merge standing: `gate.yml` and
`agent-implement.yml` were seeded, because each carried the project's
toolchain blocks, so every change to the lane's job graph reached a synced
project as a hand diff of a workflow thousands of lines long. Review before
publish alone asked for the new jobs, two new toolchain blocks, their flags
and their grants, by hand, with the lane refusing every run until they landed.
Issue #53 replaced it with a narrower promise: once a project has
`.skeleton/project.json`, a skeleton update of those two workflows is a
deterministic regeneration, never a hand diff.

**Rendered when the sync runs, from owned templates.** `.skeleton/render`
replaces whole-line markers in `.skeleton/templates/` with the steps and
grants `project.json` declares, and copies every other byte; it never parses
or serialises YAML, and the structural suite judges the committed output. Three
other designs were rejected while the plan went through three Codex
challenges:

- **A local composite action holding the toolchain, resolved at run time.** The
  workflows could then have been owned outright. But a local action's bytes
  are read from the checkout the job runs on, which a pull request controls,
  and the final gate would read its toolchain from one commit and its gate
  from another once the default branch moved under it — two config snapshots
  in one verdict.
- **A three-way merge of the seeded workflows.** It cannot reconstruct the
  project's input from a file the project edited freely, and every conflict is
  still a hand diff, of the same file.
- **Rendering the `Makefile`, `settings.json` and the Codex rules wholesale.**
  Lossy: a gate target a project disabled, a target taken out of `PARALLEL`
  because it contends for a port, a project's own deny rules, its `env`, an
  extra hook — none has a faithful field in a schema, so regenerating the file
  drops it.

The `Makefile` stays seeded (`skeleton.mk` already carries the machinery), and
the other two are merged rather than rendered.

**Settings are merged additively.** `.claude/settings.json` stays the
project's; the sync adds what `.skeleton/required-settings.json` lists —
the three hook registrations, the `Read` deny rules, the base `allow` entries —
and never removes or reorders an entry (the rule later gained one exception, `retired.allow`). A registration copied but changed —
made async, given an `if`, another timeout — counts as altered, not present, so
a project copy that runs differently never stands in for the required one.
Before this, the secret-dump guard reached a synced
project unregistered and only `make doctor`'s grep noticed; now `make harness`
fails while any required entry is missing or altered, or hooks are disabled.

**The Codex rules carry a block, and it is not generated.** The plan had the
block's Bash rules generated from `command_permissions` as well as the
skeleton's base list, so Claude and Codex could not drift. Building it showed the
opposite: `command_permissions` is what the CI lane is granted, and it never
reaches `settings.json`, so a generated mirror would have let local Codex
auto-approve a command local Claude Code still prompts for — creating the
drift the mirror existed to prevent. It was removed before the change landed. The block carries the skeleton's rules
only; the project keeps its own below it, in step with its own
`settings.json`, by hand. The sync refuses to replace a block when that would
drop a forbidden or prompt rule a project had put inside it.

**No cache after the candidate.** `final-verify` runs the project's toolchain
and then model-written code on one runner; a cache that job saves would be
restored by later runs, onto trees nobody reviewed. So the profiles it renders
— `base`, `gate`, `fallback` — refuse every cache the renderer can see, and
the fallback, which runs after the failed candidate's code, takes run steps
only, so no action the project names runs after it. The renderer refuses the
caching inputs and `actions/cache` by name, and actions that cache by default
from a list (`CACHE_ON_BY_DEFAULT`) that is a bound, not proof: an action that
caches on its own and is not on it passes. `gate.yml`'s gate job shares the
profiles, so a human pull request's gate is uncached too. The schema also lost
its `final` profile: the final gate renders `base` then `gate`, exactly what
`gate.yml`'s gate job runs, where the seeded design had left the two to a
human to keep equal.

**What the first sync of an older project costs.** A hand-kept workflow about
to become rendered is refused — nothing is written — unless it is already what
renders, was rendered before, or still holds a skeleton commit's bytes; the
human writes its toolchain into `project.json` and passes `--adopt-rendered`.
The importer the issue planned, which would have inferred `project.json` from
an old workflow, was not built in this change; the refusal names what to do
instead of guessing. Staging every write and rolling back a failed move, which
the earlier port refused because git is the rollback, is in now: every file is
generated in a preflight before the first write, then staged inside the target
and moved into place, and a move that fails puts back the ones before it.

The same change raised `final-verify`'s `make harness` steps from 30 to 45
minutes and its jobs to 225 and 120: the `make harness` job of #52's own gate
run took 25m39s on a GitHub runner, inside the 30 with little to spare.

## `make harness` runs every suite at once, and the checker remembers

Ported from the downstream-project, where the CI `harness` job had become the slowest
gate by far and held every merge. The skeleton's own serial run was no better:
`time make harness` on this machine took 30m06s before the change, the
regression suite alone 1 273 s of it (`Ran … in` from its own output), on a
host carrying other work.

**Where the time went**, read with `cProfile` on the patch-reader mutants
(one test, 100 mutants, 168 s under the profiler): PyYAML's pure-Python emitter dumping each
mutant to text before the checker reads it (36 s), `shlex` re-lexing the same
shell lines once per mutant (26 s), and one probe of the write boundary run in
a fresh temporary file on every checker run (17 s), which no memo could hit.
The checker already loaded with libyaml and kept `run_cases` and its YAML
parses for the life of the interpreter; this change finishes the job:

- the regression suite dumps with `CSafeDumper` when the PyYAML wheel carries
  it, through a named Dumper rather than a wrapper around `yaml.safe_dump`,
  which would nest once per run;
- `command_words` and the boundary probe are kept for the life of the
  interpreter, keyed on every input — the line and `ARTIFACT_DIRS`; the
  boundary's text, the `agent-denied-names` beside it, the allowlist and the
  path — and `command_words` hands each caller lists of its own;
- the checker is compiled once, not once per mutant.

The same test then took 35 s in a whole serial run of the suite on the same
loaded host (`--durations`). Two tests pin the memo: a mutant warmed
behind the clean workflow still fails and the clean one still passes after
it, and a caller editing what `command_words` returned edits nothing shared;
both fail against a memo keyed on less than its input.

**Every suite at once.** `make harness` hands `HARNESS_SUITES` to
`.github/scripts/run-parallel`, which runs each command in its own process
group with stdin from `/dev/null`, prints one line per command and the whole
log of each that failed, and exits 1 on any failure and 130 on an interrupt —
INT, TERM or a hang-up, so a closed terminal orphans nothing — which it passes
to every group. A passing command's log stays hidden except its skip lines:
the suites say `SKIP …`, `skip …` or `ok (…: skipped)` when a check could not
run here, and a hidden skip would read as a check that passed. The regression
suite runs beside them as `HARNESS_SHARDS` shards, shard `i/n` the tests whose
sorted-id index is `i` modulo `n`. The default, 4, is the vCPUs of a public
repository's standard GitHub runner; a private repository's has 2, and the
template makes projects private, so there four shards beside the other suites
oversubscribe the runner — slower, not wrong. The knobs are refused rather
than trusted: a `HARNESS_SHARDS` that is not a whole number from 1 to 999 stops
before anything runs — unchecked, a bad value launched no shard and reported
green — a shard that selects no test fails, saying the count exceeds the
suite's tests, and the checker refuses a `#` inside `HARNESS_SUITES`, since
make carries a comment across a continuation and one would silently drop every
entry after it. The shards run `python3`, not `python3 -I`, which would drop
the user site where an unprivileged `pip install pyyaml` lands — the reason
`agent-workflows.test.sh` gives for the same choice. The runner itself is
`HARNESS_RUN`, so the suite testing the recipe checks the 999 ceiling by
counting what a fake runner is handed, and launches at most four real ones.
Its inner `make` calls start clean — no `MAKEFLAGS`, no inherited
`HARNESS_*` — since `make harness HARNESS_SHARDS=2` puts the value in
`MAKEFLAGS`, where it beat every case's own; the suite re-runs itself under
that environment to prove it.

That is safe only while no suite writes a file another reads, so every suite
was read for writes outside its temporary directory. One regression test wrote
a probe into the real `.github/` for a few seconds, which every concurrent scan
of `.github/` — the structural suite's among them — would have read; the probe
is now virtual, the test asserts it never reaches the disk, and its twin
without the probe passes. The downstream-project's other case, a suite rewriting
`.claude/settings.json` beside the script reading it, does not exist here:
`allowlist-reach.test.sh` works on fixtures. So every entry stands alone, and
an entry joining two commands with `&&` is the way to serialise a pair that
one day shares a file.

Running everything at once also took away the idle CPU two suites had leaned
on. The first `make harness-linux` of the change failed both under a load
average near 78: the OpenRouter suite gave its fake server five seconds to
bind, and `run-parallel.test.sh` sent its interrupt after a fixed second and
timed its concurrency check with a clock. The server now gets up to a minute,
returning as soon as it binds; the interrupt waits for files the commands
write first, and concurrency is proven by a barrier three commands only pass
together. The second failed in the regression suite: a step bounded at 30 s
timed out on the same host. Every subprocess bound in the regression suite and
the structural checker is now one `HANG_TIMEOUT` of 600 s, a guard against a
hang and not a measure of how long a step takes, and the plan-epic suite's
lone 60 s bound went to 600 with them.

Measured on this machine, as `time make harness` on the tree that landed,
all green: 4m07s, against the 30m06s above, and 7m35s and 7m47s on earlier
runs of the change — all on a host whose load average moved between 8 and 78
over the afternoon, so the ratio is the finding and no figure is a
benchmark. `make harness-linux` took 27m05s there, in Docker on the same host.

**The review's patch-readers run at `high`, six at most.** A downstream-project run spawned
18 readers at `xhigh` for one review and hit the subscription's session limit
with no review written. A reader reads and reports; the reviewer, still at
`xhigh`, judges. The review prompt now splits a long patch into at most six
parts of about equal size, whole lots in each, and the structural suite pins
both the effort and the cap.

## `publish` re-parents a gated candidate when the default branch moved a workflow

Ported from the downstream-project. The lane's App token is minted without `workflows`,
so GitHub refuses it any branch whose `.github/workflows/` differs from the
default branch's. A workflow change merged while a run was in flight therefore
lost a reviewed, gated candidate at the push: a downstream-project epic lost every lot
that way, and a later run an 86-file candidate, after a pull request that moved
a workflow, its suites and a doc had merged past `final-verify`.

`publish` now builds the commit on the default branch when the gated parent's
`.github/workflows/` differs from it and the candidate applies there, and
always opens that pull request as a draft whose body says no gate ran on the
tree. Three shapes were rejected on the way, each by a review of the downstream-project's
change:

- **"The default branch moved only under `.github/`"** as the trigger. It
  would not have caught the incident it exists for: the change that moved the
  workflow moved a doc beside it, as lane pull requests do. The trigger is the
  workflows having moved; anything else may move alongside.
- **Re-parenting without a draft.** The gate ran on the gated parent, not on
  the tree published, and a workflow change can move the gate's own tooling.
  The draft and the banner are what keep "ready" meaning gated.
- **Guards from the event checkout.** They are read from `PARENT`, which the
  re-parent moves to the default branch, so a policy tightened there is the
  one the commit must pass (*The lane's guards come from the commit the patch
  is built on*).

A candidate that does not apply onto the new default branch keeps its gated
parent, and its push is still refused; what changed there is that the problem
names the artefact holding the patch and the parent it applies to, so the work
can be rebuilt by hand rather than rerun.

## A rate-limited review retries once, on another slot, from the tree it was handed

Ported from the downstream-project. A review hit the subscription's session limit
fourteen minutes in, and the pull request opened as a draft with no finding
from it, although another account had room. The rotation had picked once per
run and held that slot to the end (*No mid-run failover*, as
`docs/agent-loop.md` then said), so a limit on the picked slot cost the review.

The picker now names an alternate slot beside its pick, and a review job whose
model step ended on the usage limit runs once more on it. What the downstream-project's
three review cycles of the change settled, each kept here:

- **The signal is structured, never prose.** `rate_limited` is true only when
  the run ended in error and the API status was 429 or the last assistant
  message carried `rate_limit`. A limit met earlier and followed by a 401 is
  the 401's run: the first version read any assistant message and would have
  retried an expired token.
- **The retry starts from the tree the first attempt was handed, `.git`
  included, restored without running git.** The first version cleaned only the
  review's own inputs; the reviewer runs under `acceptEdits`, so an input it
  edited would have been the retry's input. The second excluded `.git`; the
  action runs `git config` there and the CLI runs git, so a config, hook or
  filter the first attempt planted would have run in the retry. The snapshot
  is taken in the step right before the model and restored wholesale.
- **A complete review is kept.** A review the limit cut short after it wrote
  both its files is stamped as before; `complete` reads the envelope as the
  stamp does — exactly one JSON value, an object — since `jq -e` alone accepts
  a stream like `1 {}` that the stamp refuses.

The skeleton's slot lookup is one dynamic `secrets[format(…)]`, not the
downstream-project's static chain, so its alternate is written in the same two spellings
as the pick — the secret-name suffix and the index — and the retry's
condition reads the index, since slot 1's suffix is empty and could not say
"none". The structural suite allows the alternate lookup on a review's
`model-retry` step alone. The implementers, referees and conflict resolution
were left out of the change: a limit there still fails that run, and
re-applying `agent:go` picks again.

## A migration number the default branch overtook is renumbered at publish

Ported from the downstream-project, where a nine-lot epic built for nearly three hours
and published nothing: another pull request had put the next migration number
on the default branch while the run built, the patch had numbered its own the
same, and the migration check refused the whole epic for a number. A number is
the one part of a migration the run cannot know in advance and publish can
decide mechanically, so `publish` now renumbers it, from the default branch's
own `agent-migration-renumber`, and opens the pull request as a draft.

The downstream-project's script hard-coded its one directory, a six-digit width, a
`.up.sql` suffix and its two manifest files. Here it reads
`.github/agent-migrations` through `agent-migration-check`'s own parser,
loaded as a module from beside it, so the two can never disagree on what a
migration is, and every listed directory is renumbered at its own width and
suffix, with or without a checksum file or a list. No field was added to the
config: width, suffix, checksum file and list were already the whole of what
renumbering needs.

What it refuses is the rule the change rests on: anything the migration check
refuses on the gated parent, since renumbering rewrites the checksum lines and
would drop an edit to them silently; any added line naming an old number,
since rewriting prose is guessing; and anything that is more than a
renumbering — the rest of the patch not applying, or the result failing the
check against the default branch. Each refusal leaves today's behaviour: the
migration check refuses the stale number, and its problem now says publish
could not renumber it.

The full review of the port added three more. Every directory's manifests are
kept out of the citation scan, since another directory's own checksum line can
carry the same digits at the same next number. A rebuilt manifest keeps its
mode on the default branch, since one tracked executable failed the final
check at 100644. And on an epic run a migration a lot owns by its exact old
path is not renamed, since the renamed file would be a path no lot owns:
`publish` hands the script route's plan, which re-checking the ownership needed
— a lot owning the directory is unaffected — rather than re-running `lots`'
whole attribution in the job that holds the push token. The citation scan's
bound was kept, not widened: an unpadded integer is not refused, the false
positives outweighing it, and the draft and its banner carry the rest.

## The referee delegates its reading, and gains no command

Ported from the same downstream-project run, whose first referee ended at 151 turns of
150 with its candidate unassembled. A referee may now hand groups of findings
to a read-only `finding-reader`, as a reviewer hands parts of a patch to a
`patch-reader`, and still alone fixes, runs and writes the ledger.

The downstream-project also granted its referees the three commands they had been refused
most, its own formatter and linter among them, as exact strings once a review
found that `make check-docs --eval='$(info $(shell env))'` printed the
environment. The port first carried the one the skeleton owns, `make
check-docs`, exactly; the full review of the port refused it. Exact stops an
injected argument, not an injected file: under `acceptEdits` the referee can
write a root `GNUmakefile` or edit `skeleton.mk` or the script the target
runs, and the command then runs that code on a runner holding the token — for
a project with no `command_permissions`, the referees' first code execution.
Every command a referee runs now comes from `command_permissions`, through
`agent`'s grant, and the structural suite refuses any other; a project that
wants `make check-docs` there grants it, knowingly, as it grants a test.

## `run_cases` reads its script from a file, bounded per case

The structural checker runs a step's own `run` once per case, every case in
one bash process. On the downstream-project it built that script as one `bash -c`
argument, and the draft matrix grew past Linux's 128 KiB cap on one argv
string: every case read as unrun on CI, while macOS, which caps only the argv
as a whole, stayed green. The script is now written to a file, and the bound on
the call grows with the number of cases, so a matrix that grows with the draft
rule does not outgrow it. `make harness-linux` exists for exactly this class of
failure (*Porting the downstream-project's lane after its first live runs: a Linux
harness, a timeout already wrong, and a closer that misread*); a regression
test now runs a script no argv string could carry on either kernel.

## The final gate's commands at once on one runner: measured on a downstream-project, refused

A downstream-project's `final-verify` ran its gate's commands one step after another and
took 23 to 96 minutes a run, so it was changed to run them at once inside the
job, through `run-parallel`. A probe then ran both shapes on one commit, each
on its own hosted runner — two vCPUs, a private repository's. One after
another: green, 34 minutes. At once: red, 35.6 minutes, every command three to
four times slower than alone, four timing-sensitive front-end tests past their
5-second bound and the longest suite within 30 seconds of its own. The change
was reverted the same day: no speed-up, and false reds. A runner with no idle
core gains nothing from running more at once on it; what was left was a runner
per command, which the next entry takes.

The skeleton's `final-verify` was already in the refused shape for part of its
gate, without anyone having chosen it: after `make harness` it runs `make
all`, whose `-j` runs every `PARALLEL` target at once on the same runner.
Nothing here measured what that costs.

## The final gate runs a runner per unit

Ported from the same downstream-project, which fanned its final gate out over a runner
per lane after the entry above: one job choosing, a matrix of legs each gating
the same patch bytes on the same parent, a fallback matrix, and a verdict job
keeping the old job's name and outputs so nothing downstream changed. The
downstream-project grouped its gate's commands into four lanes by measured times, one
per toolchain of its stack. The skeleton knows no stack, so its unit is what
it does know: `gate.yml`'s `make harness`, and each target `make all` runs.
`make gate-targets` prints the same `PARALLEL` that `make all` runs, and
`final-verify-select` asks the parent's Makefile for it — the Makefile and
`skeleton.mk` are in the write boundary's deny core, so the published tree's
are the same. No lane is named anywhere in the template, and a project that
wants two targets on one runner says so in its Makefile, with one target
running both.

Each leg runs its target with the `-j$(JOBS)` and output sync `all` uses,
read off skeleton.mk's `make gate-flags` — not through a `make gate-unit
UNIT=<t>` wrapper, a second review found, since make hands a command-line
variable on to the target, which then sees a `UNIT` that `make all` never
sets — and every leg runs to its end — the
review of the port found the first version failing fast, which cancelled the
remaining units after the first failure, where `make all` reports every
broken target. The name check the legs depend on runs in `route`'s readiness
too, from the one script, so a target name the gate would refuse costs no
model time. A project extending `all` beyond `PARALLEL` is outside the
contract, stated rather than detected: reading `all` back out of `make -pn`
was judged less reliable than the rule.

Three things differ from the downstream-project, each for a reason it did not have:

- **The pin check is a job of its own**, on the parent, with nothing
  model-written ever on its runner; the downstream-project ran it in a leg, after the
  apply. One step of one job holds the token, and both verdicts read it.
- **The conflict path has a select job too.** The skeleton's conflict verdict
  tells a resolution its stamp refused (`refused`, never chosen) from one
  that failed the gate; a matrix's one result cannot, so
  `final-verify-conflict-select` vouches once, outputs the sha256 it vouched
  for, and every leg refuses other bytes.
- **The `fallback` profile is retired.** It reinstalled what a clean removed
  on the runner that had just failed; the fallback now gates on fresh
  runners, set up by `base` then `gate` as every leg is, so the profile would
  render nowhere. The renderer refuses it with the reason, as it refuses a
  `final` profile, and the sync writes nothing until it is gone.

The downstream-project's run expected its gate to fall from 34 minutes to 12–14, an
estimate it had not measured when this was ported; the skeleton cannot run
its own lane, so nothing here measured either the wall time or the extra
runner minutes the repeated setup costs.

A review on the downstream-project found its select's decision lines checked by
membership, so a later `gated=false` — the gate skipped, read as `skipped`,
the pull request ready and ungated — or a `chosen_sha=$implementer_sha`
inserted before the output block passed. The structural suite here pins them
as one run of lines ending the step, each assigned once, with a mutant for
each insertion.

## An existing project imported: three defects the template copy never hit

An end-to-end import — a real repository with its own `Makefile` holding a
`test:` target alone, a README, a `.gitignore`, `src/` and a
`.claude/settings.json`, synced with `.skeleton/sync .` — found three things a
template copy never exercises, because a template copy starts from the
skeleton's own `Makefile` and `.gitignore`.

**An empty `PARALLEL` was a gate.** `make all` hands `PARALLEL` to a
recursive `$(MAKE)` as its goals, at recipe time, so where the `Makefile`
defines it relative to the `include` does not matter — the shipped one
includes first. What mattered was a `PARALLEL` empty or never defined: the
recursive make had no goal and ran the default goal. That is `all` itself
when the `include` comes first, which recursed until killed; otherwise it is
the project's first target, which ran alone, after which `all` printed that
every step passed — the worse case, a false green. `make gate-ready` exited 0
over an empty list, and `make gate-targets` printed nothing, so the lane's
final gate would have gated `harness` alone and passed with no project gate
run at all, and `route` would have accepted the run. Every target reading
`PARALLEL` now refuses it empty with one line naming the fix; `make doctor`
reports it; and `.github/agent-gate-units` refuses an empty list too, so the
lane is closed twice. `.github/scripts/skeleton-mk.test.sh` runs each target
against fixture Makefiles under a watchdog that kills the process group,
since the defect is a recursion and a test of it must not hang.

The review of that fix found the check literal: `PARALLEL = X=1` or `-k`
leaves the recursive make with no goal just the same, and `PARALLEL = ci`
with `ci: all` reaches `all` again inside it — each recursed, and `gate-ready`
passed. So every word of `PARALLEL` must now be a plain target name, the rule
`.github/agent-gate-units` already applied, and `all` and `gate-unit` start
their recursive make with `SKELETON_IN_GATE` set, which `all` refuses to run
under. skeleton.mk `unexport`s it, so no target's recipe sees it, and both
set it the same way, so the probe that holds a leg equal to `make all` still
does. A project target that runs `$(MAKE) all` itself is outside that guard:
the sentinel is not handed on to it, by the same unexport.

The sync stopped listing a `Makefile` that carries the include and a
`PARALLEL` for a hand diff, since it differs from the skeleton's on every
sync. Its next review found that silence also hid the skeleton's own changes
to the `Makefile` — a `PARALLEL` renamed upstream would never have reached a
project set up correctly — so the listing is quiet only while the skeleton's
`Makefile` is unchanged since the commit the lock names, and otherwise shows
that change rather than the whole file.

**The `.gitignore` was seeded**, so a project that had one got none of the
skeleton's required lines, only a listing for a hand diff — no `worktrees/`,
where `make lot` copies env files with credentials, no `.env.*`, no Terraform
state or plans, no `.codex-runs/` or `.claude/settings.local.json`. It is now
a merged kind, through the Codex rules' helper rather than a second one: the
block's lines live in an owned `.skeleton/required-gitignore`, and
`codex-block --append` puts them in. A copy of the skeleton's own
`.gitignore` kept as the reference, as the Codex rules keep theirs under
`.skeleton/upstream/`, was rejected: a file named `.gitignore` there is a
live ignore file for that directory. The conversion differs from the Codex
rules' on one point, because git reads a `.gitignore` top to bottom and the
last matching line wins: no line of the project's is moved into the block,
since moving a line above a negation the project wrote after it flips what
the two decide, and the block is appended after the project's lines rather
than set above them, so a negation the project wrote earlier cannot un-ignore
a credential the block exists to ignore. A project that means to un-ignore
one writes the negation below the end marker, and the sync lists each
negation it left above. The review found the block sharing the Codex rules'
generic `# skeleton:begin` / `# skeleton:end` markers, so a project
`.gitignore` already bracketing a section of its own with them would have
had that section taken for the block and replaced, its lines dropped; the
block now has markers of its own, `# oss-skeleton:gitignore:begin` and
`…:end`, and the Codex rules keep theirs, which synced projects carry. And
the sync now lists each tracked file the merged block matches that nothing
matched before, since git keeps tracking it silently.

**PR #60's two residuals, left at its review cap.** The final gate read `make
gate-targets` and `make gate-flags` off make's stdout, so a project
`Makefile` printing while it is parsed — a `$(info …)` — added its words to
the units and the flags: every lane pull request would have opened as a
**Gate failed** draft while `gate.yml`'s `make all` was green. And a leg ran
its target from the top-level `make` with the flags `all` uses, not through
`all`'s recursive `$(MAKE)`, so the target saw `MAKELEVEL` one lower than
under `make all`, and a project overriding `MAKE` saw its override unused.
`make gate-targets` now writes into the file `SKELETON_GATE_OUT` names, on
that invocation only, and the units step and `route`'s readiness read that
file. `gate-flags` is gone: `make gate-unit` runs the one target through the
same `$(MAKE) $(OUTPUT_SYNC) -j$(JOBS)` as `all`, named in the environment
variable `SKELETON_GATE_UNIT`, which skeleton.mk `unexport`s — the command
line, the entry above found, hands a variable on to the target through
`MAKEFLAGS`, and an exported one through its environment. The structural
suite's probe target, run under `make all` and under a leg's step, now
compares `MAKELEVEL` and `MAKEFLAGS` as well as every variable the skeleton
has used to name a unit.

## The skeleton's suites pin its shipped state, never the project's live one

An adoption audit filled in two projects the way this file tells them to — a
new one from the template, an existing one synced in — and `make harness`, the
check that is "green from the first copy", went red in both the moment the
`Makefile` targets and `.skeleton/project.json` were filled. Owned suites had
asserted the skeleton's own unfilled state against the project's live files:
`skeleton-mk.test.sh` pinned the shipped `PARALLEL` and an unready
`gate-ready`, and the regression suite mutated the live rendered workflows
assuming every toolchain a placeholder and no test grant — "both sides
configured together pass the mirror check" passed nothing to refuse once both
sides already were, and "the shipped mirrors refuse every implementer"
asserted that a project could not run its own lane. Since `make harness` is
also `make all`'s and CI's, filling a project in as documented turned its
whole gate red.

The rule kept: **a suite the skeleton owns tests either a fixture of the
skeleton's shipped files or a property any valid configuration holds, never
the project's live configuration.** The regression suite now runs on a
temporary copy of the lane's files whose `project.json` is the shipped one and
whose workflows are rendered from it, so its mutants always start from the
state they were written against; holding the live workflows to the live
`project.json` stays the structural suite's job, which it already did for any
configuration and, with `--configured`, for a filled-in one. `skeleton-mk`'s
shipped-`Makefile` cases gained a fixture with placeholders and a property of
the project's own `Makefile`: `gate-targets` lists what make reads `PARALLEL`
as, and `gate-ready` passes silently or names its placeholders.

The pins themselves were kept, not dropped: a skeleton commit that took
`harness-linux` out of the seeded `PARALLEL` or filled a seeded placeholder
would otherwise reach every fresh clone unchallenged, and the fixture's
copy of the shipped `project.json` could drift from the seeded file. They run
only in the skeleton's own checkout, told apart by its origin remote through
`.github/scripts/is-skeleton` — the test `.skeleton/sync.test.sh` already
used for its skeleton-only checks, now one script every suite shares. Gating
them on a missing `.skeleton/lock` was rejected: a template copy has no lock
either, and was one of the two projects that went red.

The check that found it is repeatable and was run on this change: a clone at
`HEAD` with the `Makefile` targets filled with trivial commands and `iac`
dropped from `PARALLEL`, `project.json` given a pinned `actions/setup-node`,
`npm ci`, and a test and a lint grant, `.github/agent-allowed-paths` given
`src/` and `test/`, then `make skeleton-render` and `make harness`. A suite
that reads a project-owned file is checked that way before it lands.

## `AGENTS.md` cut to the rules: the reasoning that left it

`AGENTS.md` is read by every agent at every session and copied into every
project, and it had grown to carry the reasoning behind its rules beside the
rules. The reference moved to `docs/sync.md`, `docs/terraform.md`,
`docs/agent-loop.md` and `docs/guards.md`; the reasoning that is history moved
here. No rule was dropped: each stays in `AGENTS.md`, stated once, with a
pointer to its detail.

**ECC.** Its own documentation says *"Do not stack install methods"* — the
plugin path and `./install.sh` place files in different locations, and stacking
them leaves two copies that drift — and warns that *"third-party re-uploads and
unofficial mirrors are not maintained or reviewed by the project and may contain
malware"*. Its rule packs in `~/.claude/rules/ecc/` are a second place
project-shaped instructions live, and two copies of one rule file were observed
contradicting each other on a checkable fact, hence one rules directory and
`AGENTS.md` winning. This repo's reviewer was renamed `oss-reviewer` after it
collided with ECC's `code-reviewer`. A clone's first agent file needs
`/reload-skills` because the sub-agents file watcher covers only directories
that existed at session start; edits to a file it already covers are live in
seconds.

**Why `make all` runs the suites under Linux.** Linux caps a single argv string
(`MAX_ARG_STRLEN`) where macOS caps only the argv as a whole, so a suite can
pass on a Mac and fail on CI's Ubuntu runner, and the gate that authorises a
commit would have run it on the wrong kernel. On a Linux host — CI, the lane's
final gate — `harness-linux` runs `make harness` directly. Elsewhere it builds
the image `.github/scripts/harness-linux.Dockerfile` describes, layer-cached,
and runs the suites in it by the image ID the build printed, never by the tag
every worktree of the clone shares. The measurement is in the entry above on porting
the downstream-project's lane after its first live runs.

**Why every reader of `PARALLEL` refuses an empty or odd one.** `make all` hands
`PARALLEL` to a recursive `$(MAKE)` as its goals, so where the `Makefile`
defines it does not matter, but a `PARALLEL` naming no goal — empty, undefined,
or only `X=1` or `-k` — leaves that make running the default goal: `all` again,
a recursion, when the `include` comes first, or else the project's first
target, after which `all` reported every step passed. And `make gate-ready`
would call a gate with nothing in it ready. So every target that reads
`PARALLEL` — `all`, `gate-ready`, `gate-targets`, `gate-unit` — refuses an empty
one, or a word that is not a plain target name, with one line naming the fix;
`all` refuses being reached again inside its own recursive make, as through a
target depending on it; and `make doctor` reports an unusable `PARALLEL` as a
`✗`. `gate.yml` then skips `make all` as it does an unfilled gate, and the agent
lane refuses before any model. A parallel failure prints every broken target
rather than stopping at the first; `--output-sync`, which keeps that output
readable, arrived in GNU make 4.0 and macOS ships 3.81, so `skeleton.mk` uses it
only when present.

**`gate.yml`'s jobs.** It names no gate step of its own beyond installing the
one Python library `make harness` imports and a runner image cannot be assumed
to ship; a CI config that re-lists the steps disagrees with the `Makefile`
eventually, silently, in the direction of CI being greener than your machine.
Its `action pins` job is the one exception, because it needs a token a make
target cannot assume: it runs the pin verifier with `--require-resolution` and
`GITHUB_TOKEN` on that step alone, so a tag comment that does not resolve fails
in CI where a local run only says it could not check. On a human pull request
it runs that pull request's own copy of the script, trusted through review; the
lane cannot write it. The `make all` job skips itself while the gate is
unfilled because a permanently red check is not a stricter gate — it is a check
people learn to scroll past, the same failure as an unrun gate reported green.

**Why the gate is not a Git hook.** It could be — `pre-commit` would make it
unskippable — and that is the trap: a full CI replay on every commit makes
committing slow, and a slow guard is the one people reach past, with exactly the
flag `dangerous-actions-blocker.sh` spends its effort refusing. Gating each lot
commit or each wave was refused on the same ground: a lot's tree is missing the
other lots, so the suite fails for reasons no lot can fix, and a run per wave on
an unfinished feature is a gate people start skipping.

**Why the lane's write boundary is an allowlist.** The first version was a
denylist of protected paths, and three escapes were demonstrated against it: a
rename moved the CI gate out of `.github/` and showed only its destination, a
non-ASCII filename was quoted past the prefix match, and `.claude/bin/docs-check`
was writable while `make harness` executes it. A denylist has to stay complete
for ever; an allowlist refuses what nobody thought of.

**Why a lot gets `full-review`, not a single pass.** A lot review used to be a
single `oss-reviewer` pass, and its weakness was never the model — nothing
argued against what came back, so a hallucinated guard and a real defect arrived
in one table wearing the same confidence. The cross-challenge separates them,
and earns more on a lot than a second pass would.

## An update says what it reverts and what it cannot write

An adoption run took a newer skeleton into a synced project and found three
things the sync did silently. A field the skeleton added to its own § Project
never reached the project, since § Project is the project's and the sync
writes only the block; nothing said it existed. A local edit to an owned file
or inside the block was overwritten, and the listing showed only an `M`, the
same letter as an upstream change. And `.skeleton/project.json` was listed for
a hand diff on every sync, though a filled one always differs from the
skeleton's placeholder — a line that is always there is a line nobody reads.

The sync now names each. § Project is still never written: the fields it
lacks are listed with the skeleton's line (`.github/scripts/project-fields`),
matched by name so a filled value counts as present. Only a field new since
the commit the lock names is listed — listing every missing one was rejected,
because a field the project removed on purpose would then be raised on every
sync, which is the `project.json` noise again. Without that commit (no lock,
or a skeleton clone that lacks it) every missing field is listed. A reverted
edit is named — its stamp no longer the lock's, and not the copy replacing it,
so an edit the skeleton now ships itself is not — and so is a locked file
deleted here, and, with no stamp to go by, a file holding no skeleton commit's
bytes. The diff it prints is the skeleton's copy at the lock's commit against
the project's before the sync: the diff from the commit the sync started on
was the first version, and it showed the skeleton's own change since mixed in
with the edit, every upstream line reading as something lost. It is kept only
as the fallback when the skeleton clone lacks the lock's commit, and says so.
CRs are ignored for these notices, so a `core.autocrlf` checkout does not name
every owned file; `--check` still compares bytes. `--check` names the
restore. `project.json` is listed only while the skeleton's renderer refuses
it.

## full-review: size rows offer, risk rows run

An automatic dual review on size alone (five production files, two hundred
lines) cost more wall-clock than it found: those diffs are large, not risky, and
the ordinary single-reviewer cycle already reads them. The downstream-project measured the
cost, and the human decided: the size rows of the threshold table in `AGENTS.md`
§ full-review now **offer** a full review in a sentence and run nothing; the rows
for a new module or interface, the guarded directories and the paths a project
cannot get wrong still **run** it, since a miss there is expensive.

The agent's own judgement stays a door. It is the one that reaches a small diff
in the wrong place, and it costs nothing to keep because it must name its ground
in one line, which keeps it auditable. § `.github/` joins the rows where full-review runs, which kept all three doors
running on every row, is superseded for the size rows only. A bot pull request
is the exception: the agent wrote its own tests, so on a bot's change the size
rows still run it (`AGENTS.md` § Before a bot pull request merges).

The same pass fixed two sentences that contradicted the rest of the file: the
sub-agents table listed both reviewers as the default, and a sentence claimed the
guards catch bulk staging. The Claude hook refuses the `--no-verify` spellings;
nothing refuses `git add -A`, so only step 7's rule holds it.

## The agent lane retired: Maestro builds, `.maestro.yml` holds the lists

**What was removed.** The CI lane behind the `agent:go` label: its workflow and
the template that rendered it, the warm-up and resync workflows, the scripts for
routing, review, referees, synthesis, token picking, diagnosis and the OpenRouter
and OpenCode paths, their suites and the regression suite that held the
workflows, and the seeded lists the lane read (`agent-allowed-paths`,
`agent-denied-names`, `agent-integrator-paths`, the review classes, the model
list). What stayed is what `/specify` and Maestro's publisher still run: the
write boundary, the brief parser, the migration checks, the issue closer, and
`agent-migrations`, which carries the checks' `width`, `suffix`, checksum and
append settings that `.maestro.yml` cannot, since Maestro refuses unknown keys.

**Why.** The skeleton carried two builders and two copies of every list. A
project onboarded onto Maestro filled `write_paths`, `deny_paths` and
`epic.integrator_paths` in `.maestro.yml` and the same lines again in the lane's
files, and `maestro-config-check` existed to hold the two equal. Each list that
could disagree did: bash `case` let `*` cross a slash where Maestro's matching
does not, and the boundary's fold lagged Maestro's. Keeping the lane would have
kept that comparison, and the lane's own job graph, App, environment and
secrets, beside a second builder.

**What was decided, and in what order.**

- **The readers moved first.** The write boundary, `spec-audit` and `spec-check`
  read `.maestro.yml` at `HEAD` before anything was deleted, so no step left the
  tree unable to answer "will Maestro refuse these paths?".
- **One owner for the matching.** The boundary became a Python script that owns
  the core, the fold and Go's `path.Match`, and `maestro-config-check` loads it
  by path rather than re-implementing it, so the two cannot disagree.
- **`maestro-config-check` checks the file alone**: what Maestro loads and what
  the boundary's core needs in `deny_paths`, with no second list to compare.
- **`.github/agent-migrations` was kept**, seeded and unchanged in shape, as the
  publish checks' own config. Moving its settings into `publish_checks`
  arguments would have made every configured project's check pass every patch
  until someone moved the config by hand, since a seeded file is reported and
  never deleted.
- **A project's populated lists are not lost.** `make doctor` fails while a lane
  list file still holds entries and `.maestro.yml` is absent or the unfilled
  template, and the upgrade procedure ports them before deleting them; nothing
  converts them automatically.
- **Schema v2 is migrated by the sync, not left to each project.** `project.json`
  v1 carried the lane's profiles and `command_permissions`; `.skeleton/render
  migrate` strips them, and the sync writes the result as a generated, visible
  write. The no-cache rule for the gate's profiles was kept, since `gate.yml`
  still runs a pull request's branch.
- **A ledger group retires the files.** `.skeleton/retired` names the group
  `agent-lane`; the sync refuses until `--retire agent-lane`, deletes the owned
  files it can prove unchanged and lists the seeded ones.

**What was given up**, listed in `docs/agent-loop.md` § What the retirement gave
up: the OpenCode implementer, OpenRouter cross-family review, the warm-up, the
resync of open lane pull requests, the final gate as a runner per target,
salvage of an unfinished run, and the structural suite over the lane's job graph.
The three contract gaps Maestro had against the lane were closed on Maestro's
`main` before the retirement.
