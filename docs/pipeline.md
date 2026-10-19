# Pipeline — reference

The rules are in `AGENTS.md` § Setup (the code index), § LLM Docs, § Pipeline, § Gate, § TDD,
§ Conventions, § Sub-agents and § Review cycle. This is what sits behind them: why each rule
has its shape, the measured figures, and the full gate target table. The
headings below mirror those sections, so a rule and its reason are found under
the same name.

## The code index

`AGENTS.md` § Setup installs CodeGraph with two commands.

Two separate steps, and the first indexes nothing: `install` only writes agent
config, `init` builds the graph. A file watcher then keeps it current, so there
is no re-index command.

## LLM Docs

**Fetch and read the relevant URL before working with that library.** Your memory
of a library's API is unreliable and silently out of date; the `llms.txt` costs
one fetch and settles it.

## 1. Spec

The audit is not the challenge: the
challenge attacks the design, the audit checks the plan covers every ask, file,
seam and unhappy path.

A change that skips the issue loses nothing: the three mandatory
sections of step 9 already carry what the issue would have held.

**The issue body carries an ordered task checklist.** GitHub renders `- [ ]` and
counts it, so progress is visible on the issue itself without a status comment
nobody writes.

The checklist's three rules are what stop it becoming ceremony:

- **Tick it when it is merged.** A
  checklist ticked at write time tracks intent, and intent is the one thing
  nobody needed recording.

**Write the plan so several builders can run at once.** A plan that reads as
one sequence gets built as one sequence, whatever the tooling underneath would
have allowed.

- **The seams are decided in the plan.** Lots left to invent their own
  seams do not compose, and integration is where you find that out.
- **The shared registry files stay the integrator's.** Keeping all of these the integrator's is what stops "they both touch
  one file" collapsing a whole feature into a single lot: overlap on a
  registry is not architectural dependence.
- **Lots run in waves.** A wave ends at its slowest lot, so
  the lot after the slowest one is free and widening past it is not.

**Neither plans nor specs are ever committed to this repo.** The
issue is the durable record, and it carries the discussion and a number the PRs
point at.

## 4. Review and fix the source

Writing docs before the review means every surviving finding invalidates a
paragraph. That is
the prose treadmill the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md) records, and its cause is the order of
these two steps, not the reviewer.

## 6. Update docs

`docs-check` runs in `make harness`. A dangling pointer fails CI.

## 10. Land

**Never merge the PR. The human does, and only when they say so.** A green gate
and clean reviews make it *mergeable*, which is a different question from
whether it should merge now — and so is "finish up": only an explicit instruction to merge this PR
is one (the rule: `AGENTS.md` § 10. Land).

## Gate

Every gate target, in full:

| Step     | Command                        |
| -------- | ------------------------------ |
| Lint     | `make lint`                    |
| Types    | `make types`                   |
| Tests    | `make test`                    |
| Coverage | `make coverage`                |
| IaC      | `make iac` — `terraform fmt -check -recursive` only, and a missing terraform CLI fails it: a warning exits 0, so CI's job reports green over a check that never ran. `validate` needs `init`, which downloads providers, so it stays out of the gate (§ Infrastructure) |
| Harness  | `make harness` — the guard suites, filled in already, the doc-link check among them, all at once through `.github/scripts/run-parallel`, the Python the skeleton owns — `.py` files and python-shebang scripts, by its lock or manifest, never the project's own — under ruff's default rules when `ruff` is on `PATH` or `HARNESS_RUFF` names one — CI and the `harness-linux` image install a pinned one there — a skip line when neither, and the skeleton's own pipefail shell scripts, which `.github/scripts/pipefail-pipes` refuses to let feed an early-exit reader (`grep -q`, `head`, `sed …q`, `awk … exit`) through a pipe: the reader's early exit kills the writer with SIGPIPE, and pipefail turns that into a failure that comes and goes with timing; native, and the target CI's `harness` job runs |
| Harness under Linux | `make harness-linux` — `make harness` natively on a Linux host, and elsewhere in a digest-pinned `ubuntu:24.04` container: Docker required on a Mac, a refusal without it |
| Doc links | `make check-docs` — every relative markdown link resolves, case-checked; anchors are not checked |
| Action pins | `make check-actions` — every action pinned to a commit SHA with a `# <tag>` comment, the tag resolved when `gh` is logged in and said when it is not |
| Setup    | `make doctor` — not part of the gate; see § Setup |
| Help     | `make help` — not part of the gate: lists every target with a `## target: description` comment, in `skeleton.mk` and the `Makefile` |
| Agents eval | `make agents-eval` — not part of the gate: behavioural eval of Claude Code and Codex on the critical rules; real model calls, so run by hand (`docs/agents-eval.md`) |
| Workflows | `make skeleton-render` — not part of the gate: regenerates `gate.yml` from `.skeleton/project.json` (§ Port the skeleton into a project); `make harness` fails while it differs from what it renders |
| **All**  | **`make all`** — the targets `PARALLEL` lists, in parallel: Lint, Types, Coverage, IaC and Harness under Linux as shipped |

`Tests` is absent from `make all` on purpose: `Coverage` runs the same suite with
the threshold attached, so listing both would run it twice.

**`make all` runs the guard suites under Linux; `make harness` stays native.**
A suite can pass on a Mac and fail on CI's Ubuntu runner, so on a Mac
`harness-linux` needs Docker, and without it refuses, naming `make harness` — it
never falls back to the native run, which would report green over the check that
did not run (the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md)).

**A silent harness is not a hung one.** One `make harness-linux` on
2026-10-15 (Apple-silicon Mac, Docker) printed 92s for its slowest suite,
`bash .skeleton/sync.test.sh`.
While the suites run, `run-parallel` prints a progress line to stderr every
`RUN_PARALLEL_PROGRESS` seconds (default 60, `0` for none). An interrupted
`make harness` keeps its logs and prints their directory, except off Linux,
where `harness-linux`'s container takes them with it.

**`make all` runs once per commit.** That is the run of record: a gate that
passed before docs, review fixes or a rebase verified a tree that no longer
exists, and a gate run three times per commit is a gate people start skipping.

**`PARALLEL` is the project's whole say over `make all`.** CI reads a `gate-ready` refusal as "unfilled, skip", so a broken
`PARALLEL` is left to `make all`, and CI goes red on it, never green. A parallel failure reports every broken target
rather than stopping at the first; `brew install make && gmake all` gives
readable parallel output on a Mac.

**A fresh clone's `make all` is red on purpose.** `harness` and `harness-linux` need no filling in, so they
are green from the first copy — the second wherever Docker runs or the host is
Linux.

**CI calls `make all` too** — the same target, never a re-listing of its steps.
`.github/workflows/gate.yml` runs `make harness`, `make all`, and an `action
pins` job that fails on a tag comment that does not resolve to its SHA. The
`make all` job **skips itself while `make gate-ready` says the gate is
unfilled**, and says so in the job summary — a permanently red check is one
people learn to scroll past, the same failure as an unrun gate reported green —
so a project that fills its targets in starts being gated with no edit to the
workflow. Its toolchain is rendered
from `.skeleton/project.json`'s `base` and `gate` profiles.

**A slow gate splits into shards.** Each shard is a
named list of `PARALLEL`'s targets, and `gate.yml` runs one matrix leg per
shard with `make gate-shard`. The
required check stays one: the `make all` job becomes the aggregator over the
legs and passes only when every leg did, so branch protection names the same
three jobs with or without shards.

**`make all` does not live in a Git hook.** The hooks stay fast and mechanical;
the gate is a discipline the pipeline states. The oss-skeleton decision history (OSS-Ventures/oss-skeleton,
docs/decisions.md) has the reasoning behind this section's rules.

## TDD

- **Any behavioral change ships with a failing test first.** A fix with no failing test first is a guess.
- **Characterization tests.** Without it,
  nothing tells you what your change broke beyond the case you meant to change.
- **An end-to-end suite, if the project has one, runs outside `make all`, asserts
  against data it seeds itself (no literal dates), and must be green on the
  default branch.** An external orchestrator's QA step, or any reviewer, runs it
  against every change, and a suite already red there fails every change for
  nothing.
- **Integration tests seed their own rows and never borrow existing ones.** A
  test that depends on whatever the database already holds passes on one
  machine and fails on the next.
- Coverage is a floor, not a target. 80% of meaningless assertions is 0%.
- **Code and tests behave identically on arm64 and amd64.** Every runner in
  `gate.yml` is `ubuntu-latest`, amd64; an Apple-silicon Mac runs
  arm64, and so does `make harness-linux` there, since its container is
  native. A test green on one has not run on the other. Floating point is
  where they part: a compiler may fuse `x*y + z` into one FMA instruction on
  one architecture and not the other, and the last bits differ.

## Conventions

- **A comment never refers to the conversation that produced it.** What the
  code does is the code's to say; a comment that needs the session to make sense
  is noise once the session is gone.
- **Generated code is never hand-edited.** A
  hand edit is reverted by the next generation, silently.
- **Dead code is deleted, not commented out.** Git holds the old version.
- **A comment that restates a rule owned by a named constant or function points to
  it — it never paraphrases it.** `see IDENTITY_FACTORS` cannot be wrong and cannot
  drift; a paraphrase does both the moment that constant changes, silently, because
  nothing type-checks a sentence. This is what makes the docs-only stop in § Review
  cycle cheap: a pointer needs no reviewer.
- **A sentence asserting a measured fact is a claim.** Provenance, not proof — a command can be pasted without being run, and a
  figure so decorated carries more authority than a bare one — but it leaves a
  population somebody else can inspect and re-derive.
- **A count of this repo's own files, checks or cases does not go in prose.** It
  is the one figure class that rots with nobody touching the sentence: the file
  changes, the number does not, and the command quoted beside it is what a reader
  uses to disprove you. A doc claiming "306 cases" while the suite prints 318 is worse than
  a doc that never counted, because the first one spends the reader's trust.
- **A refactor changes no behaviour, and lands in its own commit; a commit is
  one logical change.** A structural change mixed into a behavioural one hides
  the behaviour change from the reviewer.

## Sub-agents

Fan-out is cheap by cost policy, not by a measured claim about what a dearer
model would return.

### What is not worth delegating

- **Git — commits, pushes, PRs.** The mechanics are three commands; the work is
  the *message*, and the message needs why-this-change, what-was-rejected, and
  what the gate printed. Handing that context to a sub-agent costs more than
  writing the message with it. Worse, an agent that commits is an agent that no
  longer knows what it landed. The Claude hook refuses the `--no-verify` spellings
  and the Git hooks refuse a commit or push on `main` (§ Hooks); no guard
  catches bulk staging, which only step 7's "explicit paths" holds, and nothing
  catches a hollow message.
- **Tests.** *Writing* them is the build — RED before GREEN — so they are already
  inside step 2 and cannot leave it. *Running* the gate is one command, and
  *debugging* a failure is reasoning-bound. What a sub-agent adds in between is a
  paraphrase of the gate output, and a paraphrase is exactly how "the gate
  passed" gets reported by someone who did not watch it pass — the failure
  § Gate names first.

## Review cycle

**Both reviewers once beats one reviewer three times**: the cross-challenge is
what tells a hallucinated finding from a real defect, and a lot's single pass is
the only reading that code gets before the next wave builds on it
(the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md)).

**The integrator fixes what a review finds; the builder is not re-briefed to.**
A builder fixing its own findings is the self-classification the re-review rule
below refuses, one step earlier: it decides what its own work needed.

**Re-review only if the fixes touched real code.**

- Docs, comments, or a brand-new test file → **stop.** Nothing a reviewer reads
  has changed in a way that can hide a defect; a second pass there invents work.
- Any production source file, or any edit to a line of an existing test or
  fixture → one more cycle. New code is unreviewed code, and
  a fix is exactly where a regression gets introduced.

Read that off the shape of the diff, never off your own reading of your own fix.
The classic bad fix is a weakened assertion — production behaviour wearing a test
costume — and "weakened or merely adjusted?" is a judgement the fixer makes about
its own work. So it is not asked for: touching an existing test line buys the
pass whatever the intent, and only a wholly new test file is free.

**A fix lands two inputs, not one.** The allow case is the half that matters: two more blocking
inputs never catch a fix that started refusing legitimate work, which is how a
guard ends up firing on its own documentation.

**Hitting the cap is never silent.** The cap is a budget, not evidence of correctness, and a change that
hits it with an unresolved finding on a security boundary does not land — it
goes to a human or to a redesign. the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md) carries the run where a
cap-out shipped silently and the residual was found the next day by an unrelated
review.

The stop is deliberate, and its price — a false sentence in a comment or a doc
ships — is paid upstream, by the two prose rules in § Conventions, not by extra
cycles (the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md)).

### Reviewer tiers

**Front-end is a default, not a tier.** The Sonnet rows exist because a layout
defect is cheap to find late and an authorisation defect is not — not because
front-end code is simple.

**Name the tier in the report.** A review whose model is not stated cannot be
weighed, and the cheap tier is precisely the one a reader wants told about. It is
also what makes the retry rule above checkable: "say which model actually ran"
needs a declared model to differ from.

### full-review

- **Your judgement** — **Say which door you came through, and for this one say why, in one line.** A
  discretion that has to name its ground stays auditable; a silent one is a blank
  cheque, and the cost lands on the human either way.
