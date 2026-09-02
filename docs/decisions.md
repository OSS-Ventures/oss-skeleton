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
removing the subprocess rather than adding a check for it: the gate reads two
files and shells out to nothing.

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

The suite is 125 cases, from 27. Each shape above is one of them.
