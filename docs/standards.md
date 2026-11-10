# Standards — review, conventions, tests

`AGENTS.md` keeps each of these rules as a line. This is the detail and the
reasons behind the lines: § Review cycle, § Review budgets, § Reviewer tiers,
§ Conventions, § TDD and § Security. `AGENTS.md` § Review cycle
states the two budgets in a line each, where the agent reads them at the moment
of choosing; § Review budgets is their procedure. The tier table lives here,
under § Reviewer tiers, and `AGENTS.md` carries its rule as a sentence.

This file is always installed. A section here describes a module only for a
project where that module is on: `python3 -I .skeleton/features selected` names
the modules on. A heading in `AGENTS.md` is not the test: `## Conventions` stays
with conventions off, since the core secrets rule sits under it. A
`full-review` clause applies only where Codex is on (`AGENTS.md` § Codex); every
other clause holds with or without it.

## Review cycle

**The ordinary cycle**, for a change that was not built in lots (for every
change, in a project with lots off): implement, spawn `oss-reviewer` on the
complete diff, challenge its findings against the real code, fix what survives,
repeat while a finished cycle still finds something, freeze, docs, then the gate
on the way to the commit (pipeline step 7, once — `AGENTS.md` § Gate). It is
driven directly, not through a slash command.

**Docs are not in that loop**: they come after the source freezes, at pipeline
step 6, because writing them earlier means every surviving finding invalidates a
paragraph and the next cycle finds the stale paragraph instead of a defect.

### The review runs in a sub-agent

Step 4 spawns `oss-reviewer`, so that part is delegated. What stays with the main
agent is everything the sub-agent must not decide:

- **which depth** — ordinary cycle or `full-review` (Codex on);
- **which tier** the Claude reviewer runs at (§ Reviewer tiers): a reviewer
  picking its own model is picking how hard its own work gets looked at;
- **which findings survive**: every one is a claim to verify against the real
  code, and a reviewer is a bad judge of its own claim;
- **whether another cycle is owed** (the re-review rule below).

The agent that built the slice is never the agent that reviews it, and no
sub-agent decides how hard its own work gets looked at: that is the
self-classification the re-review rule refuses when it reads the decision off the
diff rather than off the fixer's account. Which depth to run is § full-review's
to say (Codex on); with Codex off the depth is the ordinary cycle.

### Re-review only if the fixes touched real code

Look at what the fix commit actually changed:

- Docs, comments, or a brand-new test file → **stop.**
- Any production source file, **or any edit to a line of an existing test or
  fixture** → **one more cycle** on the new diff.

Read that off the shape of the diff, never off your own reading of your own fix:
touching an existing test line buys another cycle whatever the intent, and only a
wholly new test file is free. Why this shape, and the weakened-assertion case it
exists for: `docs/pipeline.md` § Review cycle.

### A fix lands two inputs

The reviewer's reproducing input goes in as a test case that fails before the
fix, **and one input that must remain allowed**, in the same commit. If you
cannot name the input that must keep working, you do not yet know what the fix
changed.

### Three cycles at most

Only a finished review counts as a cycle. A run that died, hit a rate limit, or
fell back to a different model is a **retry**, not a cycle: a degraded reviewer
returning nothing is indistinguishable from convergence, and treating it as a
cycle spends the cap on a review that never happened. Say which model actually
ran.

- **A third cycle whose findings all sit in the first cycle's own scaffolding is
  the sign the change was over-built.** Say so in the PR and cut the scaffolding
  rather than patch it a third time.
- **Stop earlier** the moment a finished cycle produces no surviving finding. Say
  which branch you took and why: "fixes were tests only, no re-review" is a
  reportable decision, not a silent skip.
- **Hitting the cap is never silent.** It writes a named residual into the PR's
  `## Limitations`: which findings are unresolved, and what completeness was not
  established. The cap is a budget, not evidence of correctness, and a change that
  hits it with an unresolved finding on a security boundary does not land: it goes
  to a human or to a redesign.
- **Every finding is a claim to verify, not an instruction to execute.** Read the
  cited code before accepting anything. Never accept a finding whose fix is to
  weaken a test, delete an assertion, or soften a guard: that is the fix inverted.

## Review budgets

Two budgets, and they do not share. `AGENTS.md` § Review cycle states them;
this is the procedure. It applies to a feature built in lots (lots
on); without lots there is one diff and the ordinary cycle above is the whole
budget.

**What "a review" is depends on whether Codex is on.**

- **Codex on.** A lot's review is `full-review` scoped to the lot: both
  reviewers, cross-challenged, the Claude side at the lot's tier. The assembled
  review is `full-review` on Opus, always: no door to come through, because
  the budgets in `AGENTS.md` § Review cycle make it standing for anything built in lots.
- **Codex off.** A lot's review is `oss-reviewer` spawned on the lot, once, at
  the lot's tier. The assembled review is the ordinary cycle on Opus, always. The
  ceiling is the same three finished reviews of the assembled diff; what is lost
  is the second, differently-wrong reviewer and the cross-challenge, so every
  surviving finding is verified against the real code with one model's claim and
  no refutation to weigh it against.

**Neither budget is spent from the other.** Five lots cost five lot reviews
*plus* the assembled loop, and a lot review is never a reason to shorten that
loop.

**The integrator fixes what a review finds; the builder is not re-briefed to.** A
builder fixing its own findings decides what its own work needed, the
self-classification § Review cycle refuses.

**The two cycles after the assembled review are conditional, not budgeted.** The
re-review rule decides whether either is owed, and a tests-and-docs-only fix
spends neither, so the common shape is one review, not three. Three finished
reviews of the assembled diff stays the ceiling.

**A lot's review** runs when its builder finishes and before the lot merges.
Give `oss-reviewer` the worktree's **absolute path** and the lot's **base
commit**: a linked worktree shares the repo's refs, so `main...HEAD` inside one
spans every wave merged before this lot, and a sub-agent inherits no working
directory, so every path it resolves, file reads as much as git commands, lands
in the main repo until the path anchors it. A run that died, was rate-limited or
fell back to another model is a **retry**, not the review, and a lot whose review
never finishes does not merge. **The integrator owns the findings, not the
builder**: it challenges them and fixes what survives, in the lot's worktree,
before the merge.

**The three-cycle cap lives on the assembled diff**, not per lot, and **a lot
review is never a substitute for it**: a defect in how two lots compose only
exists once they are composed, and an integrator's edit inside a lot's files is
reviewed there and nowhere else.

## Reviewer tiers

**The Claude reviewer's model is read off the diff, not fixed.** `oss-reviewer`
pins `opus` in its frontmatter, so the tier is chosen by passing `model:
"sonnet"` on the `Agent` call and by nothing else. The override is **downward
only**, which is the direction that fails safe: forget it and you get the more
careful reviewer, not the cheaper one. Codex's own model (Codex on) is its
config's business and is not varied here.

| The diff is | Tier |
| ----------- | ---- |
| On a run row of the full-review threshold: `.github/`, `terraform/`, `.githooks/`, `.claude/hooks/`, a migration directory, a new public interface, whatever this project cannot get wrong | **Opus** |
| Carrying an invariant no single test states — concurrency, a parser, a permission check, a state machine, money | **Opus** |
| Presentation front-end: components, layout, styling, copy, a story or a snapshot | **Sonnet** |
| Mechanical: config, fixtures, a rename, a generated file, a scripted refactor | **Sonnet** |
| Anything you had to deliberate over to place | **Opus** |

**Front-end is a default, not a tier.** The rows of the table above are
read against what the code *does*, never the directory it sits in: a component
that interpolates untrusted HTML, decides what a user may see, or holds a token is
on the Opus rows whatever else is in that folder. Why the Sonnet rows exist, and
why the tier is named in the report: `docs/pipeline.md` § Reviewer tiers.

### The expected minimum tier an issue carries

**Every issue `/specify` files that describes a change carries one line, in its
English detail and never in the recap**, in exactly this grammar:

```
Expected minimum reviewer tier: Sonnet — <reason>
Expected minimum reviewer tier: Opus — <reason>
```

- **A standalone issue**: the minimum for its pull request's review.
- **A lot issue**: the minimum for that lot's own review (§ Review budgets).
- **An epic**: always Opus, since it describes the assembled diff, which is
  reviewed on Opus whatever it contains.
- **A decision issue, or one carrying only questions**, has none: it describes
  no diff.

**It is advisory, and a floor.** The tier of the human-driven review is the
higher of the line and the tier the real diff earns in the table above: the
line can raise it, never lower it, since it was written before the code
existed. `spec-check` refuses a line that is not in the grammar, and an epic's
that is not Opus (`tier-malformed`); the session audit also refuses an issue
without one (`tier-missing`, `docs/lots.md` § Delivery units), and the filed
auditor names one missing as filed. The `Expected size` line follows the same
split: `size-missing` at the session audit only, `size-malformed` everywhere.

**It is temporary.** oss-maestro will pick its own review tier from the risk
paths of each diff, Sonnet for presentation front-end and mechanical changes,
Opus for anything sensitive, its referee and synthesis staying on Opus; the
contract sync that brings that in replaces this line.

## Conventions

The one-line rules are in `AGENTS.md` § Conventions; this is the detail of
those that have more than their line.

- **Files and functions.** Files stay focused (~400 lines, 800 hard max);
  organize by feature, not by type. Roughly 50 lines is the signal to split a
  function, not a hard cap the way file size is. Nesting past four levels is
  restructured with early returns or a guard clause rather than another `if`.
  **A feature never reaches into another's internals**: it uses what that feature
  exports. **An entry point** (a route, a command handler, a shared UI component)
  **holds no business logic**; it calls into the feature that owns it.
- **Named constants.** A repeated or non-obvious literal gets one; a well-known
  one (an HTTP status, `0`/`-1` as an index, a single-use local whose name already
  says what it is) does not. `oss-reviewer`'s own skip list refuses to flag those,
  so a rule demanding them here would fight the reviewer that enforces it.
- **Config and outbound HTTP.** Config goes through one typed module, never
  scattered `process.env` / `os.environ` reads. **All outbound HTTP goes through
  one boundary client per outbound service**, the sibling of that module: base
  URL, auth, timeout, retry and error mapping live in it, never in a call site's
  own `fetch` / `requests` call. A vendor's own SDK can be that client.
- **Comments.** A comment says a non-obvious why, or points to the rule's owner,
  and never refers to the conversation that produced it ("as discussed", "per the
  review", "the new approach"). A comment that restates a rule owned by a named
  constant or function points to it and never paraphrases it. A workaround
  comment names the problem it works around (the upstream issue, the version, the
  failing input) and the condition for its removal (the fixed version, the closed
  issue, the input that no longer fails). It leaves with the problem: the change
  that removes the problem deletes the workaround and its comment in the same
  commit. Its enforcing mirror is the Conventions checklist of
  `.claude/agents/oss-reviewer.md` § Checklist. Why: `docs/pipeline.md`
  § Conventions.
- **Generated and dead code.** Generated code is never hand-edited: change its
  source and regenerate. Dead code is deleted, not commented out.
- **One derivation owns a rule, and its named mirrors move with it.** A
  predicate, a mapping or a comparison that more than one place needs is written
  once and called; where a mirror cannot be a call (another language, a doc, a
  schema), name it next to the owner so a change finds it. Never re-spell the
  comparison inline.
- **A surface that opens another hands over what it resolved**: the id, the row,
  the decision. It never makes the target re-derive it from a label or a query
  that can resolve differently the second time.
- **Rows are found by a stable handle, never by the label shown to a user.**
  Labels are edited, translated and duplicated; a lookup that matches more than
  one row is a refusal, not a pick of the first.
- **Naming.** `camelCase` for variables and functions, `PascalCase` for types,
  interfaces and components, `UPPER_SNAKE_CASE` for constants, a boolean prefixed
  `is`/`has`/`should`/`can`, a custom hook prefixed `use`. The `<placeholder>`
  convention in `AGENTS.md` is the one deliberate exception.
- **A sentence asserting a measured fact is a claim, verified like code.** Every
  figure in a doc and every "because X" in a comment is checked against the thing
  it cites *before* it is written; the review may deliberately not run on it. Name
  the population a number was measured over and the instrument that produced it:
  the common failure is a statistic true of some population and not of the one the
  sentence is about. A figure quoted in `AGENTS.md` carries the command that
  produced it, re-runnable verbatim, or is not quoted.
- **A count of this repo's own files, checks or cases does not go in prose.**
  Provenance is not enough here: name the command and let it answer. A comparison
  rots the most quietly ("under two thirds", "about half"), since re-running the
  quoted command does not re-check the adjective. Keep the figure only where the
  number *is* the finding, such as a review's counts or a version floor, and write
  it in the past tense tied to the run that produced it, where it stays true.
- **A refactor changes no behaviour, and lands in its own commit; a commit is one
  logical change.** Refactor what blocks the task at hand, not everything you see,
  and stop once the task is easy to do. The exception: when the refactor is itself
  the task of a signed issue, that clause does not apply and the task is exactly
  the findings the issue names, all of them and nothing beside them. Its
  enforcing mirror is the Scope category of `.claude/agents/oss-reviewer.md`
  § Checklist, which applies it when the caller hands over the issue's refactor
  contract.
- **Commit types.** `feat:`, `fix:`, `refactor:`, `docs:`, `test:`, `chore:`,
  `perf:`, `ci:`. Git rules live in pipeline step 7.

### Module depth

Three terms, defined here and nowhere else.

- A **deep module** has an interface small beside what it hides; a shallow one
  costs its callers about as much as the code behind it.
- A **seam** is where two parts meet so each can change without the other. It is
  the sense of a plan's seams in `docs/lots.md` § Planning in lots (shared types,
  signatures, paths, the config contract).
- **The deletion test**: imagine the module deleted and its body inlined at each
  caller. Count the callers and what each would then have to hold. If the
  complexity vanishes, it was a pass-through, so inline it. If the same
  complexity reappears at each caller, it earns its place.

A declared boundary passes the deletion test even when it only forwards. The one
boundary client per outbound service and the one typed config module (the bullets
above) earn their place by being the one place a change lands, and so does a port
the project declares. The wrapper row of `.claude/agents/oss-reviewer.md`
§ Checklist and the category grid of the audit module enforce this rule and
restate none of it.

## TDD

Non-negotiable, and enforced by the runner's own threshold rather than by
inspection, so a drop fails the gate instead of being noticed later. The cycle is
**RED** (write the failing test first, run it, watch it fail), **GREEN** (the
smallest implementation that passes), **REFACTOR** (clean up with the test still
green). Why each rule has this shape: `docs/pipeline.md` § TDD.

- **Behaviour and characterization.** Any behavioral change ships with a test
  that fails before the fix and passes after. Code with no tests gets a
  characterization test before it is changed: one that pins what the code does
  today, right or wrong, and passes.
- **Coverage.** The floor is **80%** (lines and branches), configured in the test
  runner so CI enforces it; `AGENTS.md` § Project names where. Coverage is a floor,
  not a target.
- **Never weaken a test**, delete an assertion, or soften a guard to make the gate
  pass. That is the fix inverted.
- **A test that cannot fail is strengthened, never deleted.** Strengthen it and
  watch it fail once against a broken version of the code; deleting it is the
  weakened assertion of the bullet above. A test cannot fail when it asserts what
  it just set up, mocks the unit it claims to test, or still passes with the code
  under test removed. Its enforcing mirror is the Tests checklist of
  `.claude/agents/oss-reviewer.md` § Checklist.
- **Hermetic.** No real network, no real model calls, no shared mutable state
  between tests. A test that *can* reach a live service is non-hermetic even if
  today's fixture happens to keep it unreachable. A local or per-lot test database
  the suite owns is not a live service.
- **A skipped integration suite never reads as green.** The test command, when
  integration tests need a database, refuses an empty database URL, rather than
  skipping the tests and reporting a passing gate over code that never ran.
- **End-to-end.** If the project has a suite, it runs outside `make all`, asserts
  against data it seeds itself (no literal dates), and must be green on the
  default branch. Run it in CI or nightly from the start, or keep a named
  quarantine list that `AGENTS.md` § Project's E2E suite points to.
- **Integration tests seed their own rows and never borrow existing ones.**
- **arm64 and amd64.** Code and tests behave identically on both. Where exact bits
  matter (a digest, a golden file, generated data, a float equality) force the
  rounding; in Go, `float64(x*y) + z`: the spec forbids fusing across an explicit
  conversion, and other languages have their own equivalent. Before reporting a
  test that pins numbers as passing, run it on the other architecture too:
  `GOARCH=amd64 go test …` under Rosetta, or the suite in a `docker run
  --platform linux/amd64` container.
- **No flaky tests** (`no-flaky-tests`). A test that passes or fails on timing is a
  bug in the test, and one that fails once on `main` stops everyone's gate.
  - **No wall-clock assertion and no sleep-based wait.** Never assert that something
    took less than N milliseconds, and never `sleep` and hope: inject a fake clock,
    or wait on a counted condition (poll a predicate a bounded number of times, wait
    for the n-th event), so the test's verdict does not depend on how busy the
    machine is.
  - **Benchmarks are opt-in.** A benchmark lives in its own make target, never in
    `PARALLEL`, so `make all` never runs it; it runs when someone asks for it.
  - **New or changed tests are re-run in CI.** The `flake check` job of the
    rendered gate runs `make flake-check`, which re-runs the test files a pull
    request adds or changes (`make test-changed`) `SKELETON_FLAKE_RUNS` times, 3 by default
    (`docs/pipeline.md` § Gate).
  - **A flake on `main` is a bug, fixed the same day.** Whoever sees `main` red on a
    test that passes on a re-run opens the issue that day, naming the test and the
    failing run; the fix is that day's work.
  - **Quarantine is temporary and names its issue.** A quarantined test is skipped
    through the test runner's own skip, its reason reading `quarantine: #<issue>`
    (`pytest.mark.skip(reason="quarantine: #123")`, `it.skip` with the reason in a
    comment on the same line, `t.Skip("quarantine: #123")`), so a search for
    `quarantine: #` lists every one. It leaves when the fix lands, or when the test
    is deleted and its issue closed; never otherwise.
  - **What the skeleton enforces.** Only the re-run is enforced, by the CI job.
    The rest, the clock, the benchmarks, the same-day issue and the quarantine, is
    policy a reviewer holds you to. Not even the re-run is enforced in a project whose toolchain
    has a `packages_token` install step, or that turned the tdd module off: its
    flake check job skips (`docs/pipeline.md` § Gate), so there the whole rule is
    policy.
- **Structure and names.** Arrange-Act-Assert, and name a test for the behavior it
  pins (`returns empty array when no rows match`), never for the function under
  test (`test getRows`): the name is what a failure report shows first.

## Security

The rules are in `AGENTS.md` § Security. `oss-reviewer` checks them at review time
through its context-loading table (auth, tokens and crypto, an HTTP route's
middleware chain, a database query) and its Security checklist, which replaces a
separately run checklist that nobody re-reads before committing. A project with
review off has no reviewer to check them, so the section there opens with "Check
these yourself before committing".

- **Secrets.** None in source, a fixture, or a log line; they come through the one
  typed config module, never inline.
- **Queries.** Every query against a datastore is parameterized, never built by
  concatenating untrusted input into a query string.
- **HTML.** Output rendered as HTML is escaped, or comes from a templating layer
  that escapes by default; untrusted input never reaches `innerHTML` or its
  equivalent unsanitized.
- **Routes.** An HTTP route carries the authorization check and the rate limiting
  it needs, read off the diff and its middleware chain, never assumed from a
  sibling route that happens to have one.
- **Errors.** An error surfaced to a caller never repeats a secret, a stack trace,
  or an internal path; log the detail server-side and return a generic message.
- **Where the project ships a client bundle, it is public.** Assume every chunk is
  fetchable by anyone who can load the app: what is in the bundle is published,
  whatever the route guards say.
- **One authorisation predicate, never re-spelled inline.** The check lives in one
  function every entry point calls (§ Conventions, one derivation owns a rule); a
  copy at a call site drifts from it unnoticed.
- **Role comes from the verified token**, never a request parameter the caller can
  set; in a multi-tenant project, so does the tenant. A missing grant, claim or
  role fails closed: denied, not defaulted.

**Found one anyway?** Stop before shipping anything else. Fix it, rotate whatever
secret was exposed, and check the rest of the diff, and adjacent code with the
same shape, for the same defect: one instance of a pattern is rarely the only one.
