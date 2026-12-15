# Codex — reference

The rules are in `AGENTS.md` § Codex. This is the detail behind them: how the
CLI actually behaves, what the launcher pins, and how the plan gate reads its
evidence. Every claim here was found by getting it wrong on `codex-cli 0.146.0`,
and the version matters — § The version floor pins it for that reason.

## Config layering

`.codex/config.toml` sets the model and sandbox defaults, and it **is** layered
over `~/.codex/config.toml` — which is worth proving because the obvious check
says otherwise. `codex doctor`'s `config.toml` row prints only
`~/.codex/config.toml` wherever you run it; the effective model is what tells you
the truth:

```bash
cd <repo> && codex doctor | grep -A1 '✓ config'   # → gpt-6.3-astra, the project file
cd ~       && codex doctor | grep -A1 '✓ config'   # → whatever ~/.codex sets
```

Project `.codex/rules/` is loaded too — `codex exec --help` on `--ignore-rules`:
*"Do not load user or project execpolicy `.rules` files"*. Hooks are the
exception: Codex resolves hooks through its plugin system (`~/.codex/config.toml`
plugin entries plus a per-hook `trusted_hash`), so a project-level
`.codex/hooks.json` is never loaded and any guard placed there is silently inert.

## The launcher

```bash
.claude/bin/codex-run review --base main      # the built-in reviewer, scoped
.claude/bin/codex-run review --uncommitted    # …against the working tree instead
.claude/bin/codex-run ask "<prompt>"          # free-form, forced read-only
.claude/bin/codex-run check                   # CLI present and >= the floor
```

`check` runs everything up to the version comparison and exits, printing what it
found. It exists so `make doctor` can ask whether Codex is usable without
re-implementing the floor and drifting from it: a CLI that is present and too old
fails every later run, which is not "set up".

Background the other two through the Bash tool's own background mode. It prints
`thread_id=<id>` and `output=<path>`; the findings are in that file. It exits
non-zero unless the CLI met the version floor, `codex` exited 0, **and** the
event stream carried a terminal `turn.completed` — a thread that opened and died
is not a run. Only then does it write the receipt the plan gate reads, at
`.codex-runs/receipts/<thread-id>`: thread id, kind, `cwd`, branch, `HEAD`, a
hash of the prompt, and a finish time.

`review` shells to `codex exec review --json -c 'sandbox_mode="read-only"' <scope>`
with no prompt argument. `ask` shells to `codex exec --json --sandbox read-only`
with the prompt; `challenge` adds `-m gpt-6.3-astra`, pinned so a plan is challenged by Astra whatever the project config says, while `review` and `ask` use the project config's model, `gpt-6.3-astra` in the seed. The seed is copied only when a project has no `.codex/config.toml`, so a project synced earlier keeps its own `model` until it edits that line. All are read-only; the two spellings are the CLI's, not ours —
see the table.

**A run codex-run launches never launches another.** Codex discovers the repo's
skills on its own, in every run, including the reviewer; a skill that calls
`codex-run` would have Codex launch itself, and a reviewer that could write
would edit the tree it reviews. So every run carries `CODEX_RUN_ACTIVE=1`, and
`review`, `ask` and `challenge` refuse to start while it is set; `check` still
answers, for `make doctor`. Whether the variable reaches Codex's own shell
commands is Codex's `shell_environment_policy`; the read-only sandbox holds
either way.

## Why the launcher exists — the traps

| Trap | What actually happens |
| ---- | --------------------- |
| `codex exec` without `</dev/null` | Prints `Reading additional input from stdin...` and hangs forever when stdin is neither a TTY nor closed |
| `codex exec review --base main "<instructions>"` | `error: the argument '--base <BRANCH>' cannot be used with '[PROMPT]'`. Same for `--uncommitted` |
| A prompt-only `codex exec review "<instructions>"` | Accepted, and silently an unscoped `Custom` target — the free-form path with no diff scope |
| `--output-schema` on a review | Accepted and **ignored** (openai/codex#38545). Output is prose. Do not write a parser expecting JSON |
| `codex exec review --sandbox read-only` | `error: unexpected argument '--sandbox' found`. Review takes its sandbox from config; only `codex exec` accepts the flag |
| `codex exec review` with no sandbox setting | Inherits `.codex/config.toml`'s `workspace-write`: the reviewer can, and did, edit the tree it reviewed. `-c 'sandbox_mode="read-only"'` is the form review accepts |
| `-o FILE` to get the thread id | `-o` holds only the final message. The id needs `--json` |

Review output is prose: `[P1] summary — path:line` blocks with a paragraph each.

**Adversarial review is `ask`, not `review`.** Since custom instructions and a
semantic target cannot be combined, scope the diff yourself and hand it over:

```bash
.claude/bin/codex-run ask "$(printf 'Argue against this change…\n\n%s' "$(git diff main...HEAD)")"
```

**Never a sub-agent that shells out to a generic Codex turn for a review.** Any
free-form run used *as* a review — `codex exec review "<prompt>"`, or the `codex`
tool exposed by `codex mcp-server` — loses the diff scope and the verdict.

That is also why this repo does not drive Codex over MCP. `codex mcp-server`
exposes exactly two tools, `codex` and `codex-reply`, both free-form sessions;
there is no reviewer among them (probed with a `tools/list` request over stdio).
It also blocks the turn, which the concurrent double review in `full-review`
depends on not doing.

## When to reach for Codex

**Codex may be invoked on the agent's own initiative** — no human authorisation
is needed. Reach for it when a second, differently-wrong model earns its cost:
challenging a plan (mandatory, below), refuting review findings, a second opinion
on something the agent is not sure about, or the double review `full-review` runs.

Codex reads the same `AGENTS.md` as Claude Code and needs no plugin: the `codex`
CLI is a hard dependency (§ The version floor), and `.claude/bin/codex-run` is the
only way this repo calls it. `.codex/` carries no hooks (§ Permissions).

An agent that is Claude Code or Codex runs the review procedure from its own
skill: `.claude/skills/full-review/SKILL.md` or `.agents/skills/full-review/SKILL.md`.
Both call `codex-run review` and `codex-run ask` and nothing else of Codex.

**The codex module needs nothing of the review module.** The plan challenge,
`codex-run ask` and the plan gate's hook read no reviewer agent and no review
rule; only `full-review` spawns a Claude reviewer, and it falls back to a
`general-purpose` agent on Opus where `oss-reviewer` is not installed
(`.claude/skills/full-review/SKILL.md` § 2. Launch both).

## Challenging a plan

On Claude Code the call comes before `ExitPlanMode`; on another agent, before the
plan is handed over. With `codex` on the hook's PATH the gate denies until the
marker is written with `echo <thread-id> > "$MARKER"` (§ The plan gate), once per
plan; without it the gate opens with a reminder and the plan says it was not
challenged.

`codex-run challenge "<challenge prompt + full plan text>"` is the call the gate
accepts (§ The plan gate): `challenge`, not `ask`, because `ask` is also how
review findings are refuted, and a gate that took it would count any free-form
Codex turn as a plan challenge.

Ask it to attack, not to approve: wrong assumptions, constraints missed, a simpler
approach that makes most of the plan unnecessary, what breaks first in
production, what the plan silently decided without saying so.

Its objections are claims, not instructions: verify each against the real code,
fold in what survives, and list what was rejected, and why, in the plan itself, so
the human sees the disagreement rather than a plan that quietly absorbed it. A
trivial or purely mechanical plan still gets a challenge, a short one: the gate
asks for evidence that one happened, not for a long one.

## The plan gate

`.claude/hooks/plan-challenge-gate.sh` runs as PreToolUse on `ExitPlanMode`. It
denies until the marker `${TMPDIR:-/tmp}/claude-plan-challenged-<session>` names
a Codex thread this repo can show actually ran here, then consumes the marker,
so it denies once per plan and cannot loop.

**The marker is a thread id, never a path.** Blanks at its ends are trimmed, and
the rest must be a whole lowercase 8-4-4-4-12 hex UUID before it becomes the
receipt's file name or a `find` pattern; anything else — `../x`, a glob, a
prefix, an inner blank — is denied and the marker removed. `codex-run` holds the
id Codex reports to the same shape before it writes a receipt named by it; the
two patterns name each other.

Three legs, because none is enough alone:

0. **The mode.** The receipt's `kind` must be `challenge`. Absent counts as
   wrong, so a hand-written receipt cannot pass by omitting the line, and the
   comparison is exact rather than a prefix — `challenger` and `CHALLENGE` are
   both refused. This leg is newer than the other two and the reason is in
   the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md): the receipt always carried the mode, nothing read it, and
   a `codex-run review` therefore satisfied the plan gate. `ask` is refused as
   well, because `AGENTS.md` § Codex spends it on refuting review findings and on
   second opinions.

   It is checked first, and that ordering is load-bearing in one direction only:
   `codex-run` writes `kind=` ahead of every field whose value an invoker can
   influence, so a newline smuggled through `CODEX_RUNS_DIR` appends a *second*
   `kind=` line that `head -1` never reads. `.claude/bin/codex-run.test.sh` pins
   that order, because a reordering of that block would make this leg spoofable
   with an environment variable.
1. **The receipt** `.codex-runs/receipts/<thread-id>`, written by `codex-run`
   only after a finished run. Its `cwd` must be this checkout and its
   `finished_at` within `MAX_AGE_SECONDS` (two hours), so a challenge from
   another checkout or from yesterday does not count. It is self-issued, and
   therefore forgeable.
2. **The rollout** Codex itself wrote for that thread id, `rollout-*-<id>.jsonl`
   under `$CODEX_HOME/sessions` (`~/.codex/sessions` when `CODEX_HOME` is unset).
   This is the leg the agent does not author. It is found with `find … -print
   -quit`, never a `**` glob — these hooks run under macOS Bash 3.2, where
   `shopt -s globstar` is an error and `**` stays a literal.

Leg 2 is not the upgrade it looks like: the probe it replaced read a local JSON
file under a plugin's data directory, no less writable by hand than a receipt.
What actually improved is that nothing shells out any more.

It **fails open** if `jq` is missing, if the input is unreadable, or if that
sessions directory does not exist — the last of those skips leg 2 rather than
denying, because an `--ephemeral` run legitimately leaves no session to find. It
also opens, **with a reminder**, when no `codex` is on the hook's PATH: the
challenge cannot run there, `AGENTS.md` § Codex says to skip it and say the plan
was not challenged, so the hook prints a `hookSpecificOutput.additionalContext`
reminder (no `permissionDecision`, exit 0) and `ExitPlanMode`'s own approval still
shows. With `codex` on the PATH every leg above holds unchanged. A Codex
installed where the hook's PATH does not reach reads as absent, and one on the
PATH but below `codex-run`'s version floor, or not logged in, still holds the gate
closed (`make doctor` reports it). The reasoning and the rejected options are in the oss-skeleton decision
history (OSS-Ventures/oss-skeleton, docs/decisions/). A broken hook must never strand you in plan mode. Read the
gate for what it is: **a stop for a rushed agent, never for a determined one.**
Remove the hook entry from `.claude/settings.json` to turn it off.

Self-test: `bash .claude/hooks/plan-challenge-gate.test.sh`, which prints its
own count — it said thirteen here until the `kind` leg above added to it.
The ones that carry the design: an empty marker, a receipt from another checkout,
a receipt outside the age window, and a perfectly shaped receipt with no rollout
behind it. The two failures that shaped this design — an empty marker anyone
could `touch`, and a probe through a `node` that hooks cannot find — are in
the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md).

## Permissions

`.codex/rules/default.rules` mirrors `.claude/settings.json`'s allowlist with
`prefix_rule` entries, in two parts, except what a `prefix_rule` cannot make exact:
`git fetch` and `rg` (whose `--upload-pack` and `--pre` run a program) are not
allowed here, so they prompt, and the exact `Bash(terraform init -backend=false)` is not mirrored. A sync drops an old `allow` line for either from a
project's block with the printed notice, and does not refuse (they are not guards). Between `# skeleton:begin` and
`# skeleton:end` sit the skeleton's rules, the Codex form of the `Bash` entries
`.skeleton/required-settings.json` requires in `settings.json`; below the end
marker sit the project's own, kept in step with its own `permissions.allow` by
hand (`.claude/rules/skeleton-hooks.md` § Codex — `.codex/rules/`); `allowlist-reach --check` does not judge a project's own rules for `rg` or `git fetch`, and an unmarked rules file keeps its old grants until the project deletes them by hand. The sync rewrites the block with
`.skeleton/codex-block`, prints every line it drops, and refuses — writing
nothing — when a dropped line is a guard, a rule whose decision is set to
anything but `"allow"`, since a forbidden or prompt rule put inside the block would
otherwise vanish. A guard line of the old block is replaced, not dropped, only when
the previous skeleton file holds that same line, so it was the skeleton's own
earlier version and never the project's, and the new block holds a guard line the
previous one did not, with the same decision literals and the same
`justification = "..."` argument, read outside comments and strings. Each new
line replaces one old line. The previous file is `.skeleton/upstream/.codex/rules/default.rules`,
handed over as `--previous` only while it is byte-identical to a blob of some
revision of the skeleton's rules file and is a regular file, not a link (binding
it to the lock stamp is a possible hardening, not done). A replaced line is
listed as replaced. Anything else refuses as above: a project's own guard that
copies a skeleton justification, a narrowed copy, and every guard when no previous
file exists (a project synced before it was kept). **Any skeleton edit to its own
non-allow line other than a change that keeps its decision and justification**
(a pattern changed, widened or narrowed, is taken; a reworded justification, a
changed decision, a removal is not) refuses every synced project, by design; when
the refused lines are all the skeleton's own earlier lines the message says so and
tells the project not to move them, and the fix is upstream. A file with no markers is converted once: each line identical
to a line of the skeleton's block moves into it, every other line stays below,
and both lists are printed. `make harness`, through `.skeleton/sync --check`,
fails while the block differs from the skeleton's copy the last sync kept at
`.skeleton/upstream/.codex/rules/default.rules`.

On the Claude side, the merge adds the required entries to
`settings.json` without touching the project's (`docs/secret-dump-guard.md`).

It mirrors the `allow` and `ask` lists: the skeleton's block carries, as
`decision = "prompt"` rules, the infrastructure writes `permissions.ask` lists
(`docs/guards.md` § Infrastructure writes prompt). The `Read` deny rules
on credential paths and the secret-dump hook (`docs/secret-dump-guard.md`) are
Claude Code's, and nothing in `.codex/` stands in for them. `codex exec` itself is deliberately **not** allowed on
either side: `.codex/config.toml` sets `sandbox_mode = "workspace-write"`, so a
bare prefix would authorise a write-capable session on any prompt, and would also
cover `--dangerously-bypass-approvals-and-sandbox`. The read-only guarantee for
`ask` and `review` lives inside `codex-run`, where a permission prefix cannot reach. Verified
for `ask` behaviourally: an `ask` told to write a file answered *"Denied: the
read-only sandbox blocked the write"*. Verified for `review` from its rollout
under `~/.codex/sessions`, whose turn context records the effective sandbox: on
0.160.1 a `codex-run review` recorded `"sandbox_policy":{"type":"read-only"}`,
where the reviews launched before the override recorded `workspace-write`.

## The version floor

`codex --version` must be at least the floor `.claude/bin/codex-run` enforces, and
`codex login` is needed when `codex doctor` reports auth is not configured. The
CLI is a hard dependency for the plan challenge and for `full-review`, and for
nothing else: an agent that is neither Claude Code nor Codex can skip it and lose
those two things. On Claude Code a machine with no `codex` on the hook's PATH is
not stranded in plan mode: the plan gate opens with a reminder (§ The plan gate).

`codex-run` refuses rather than guesses below its version floor, 0.146.0: the flags and event
names it pins are a 0.146.0 contract, and this doc lists what silently
changes shape when they are wrong. `codex doctor` is the fastest way to see auth,
sandbox and effective config in one place.

## What the plan gate proves

`.claude/hooks/plan-challenge-gate.sh` holds the door. Three legs — what the run *was*, a `codex-run` receipt, and the
rollout Codex itself wrote — and every fail-open condition is in § The plan gate.

**What it proves, and what it does not.** It proves a challenge run finished in
this checkout inside the window. It does **not** prove *which plan* was
challenged, and a plan hash cannot close that here: `AGENTS.md` § Plan challenge requires folding
the surviving objections into the plan, so the plan reaching `ExitPlanMode` is by
design **not** the plan that was challenged — strict matching would deny exactly
those plans whose challenge did something. Read the gate for what it is: **a stop
for a rushed agent, never for a determined one.**
