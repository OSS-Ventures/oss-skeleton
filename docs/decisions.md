# Decisions — what was tried, what replaced it, and why

`AGENTS.md` states rules and stays lean. This file holds the history behind
them: the version that failed, the measurement that showed it, and what was put
in its place. A reader who wants to know *why* a rule is shaped the way it is
comes here; a reader who wants the rule does not need to.

One entry per decision. Newest at the bottom. An entry is never edited into
agreement with a later change — add a new entry that supersedes it.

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
again.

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
