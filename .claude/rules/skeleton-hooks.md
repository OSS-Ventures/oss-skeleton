---
paths:
  - ".githooks/**"
  - "**/.githooks/**"
  - ".claude/hooks/**"
  - "**/.claude/hooks/**"
  - ".claude/settings.json"
  - "**/.claude/settings.json"
  - ".codex/rules/**"
  - "**/.codex/rules/**"
---

# Hooks and permissions — path rule

The skeleton's, replaced by every sync. `AGENTS.md` § Hooks names the three
layers; this file is the rules for changing any of them. The reasons are in
`docs/guards.md`.

## Git — `.githooks/`

Needs `core.hooksPath` (`AGENTS.md` § Setup). Protected-branch guard on
`pre-commit`, `pre-merge-commit` and `pre-push`. Git enforces it, so it covers
Claude Code, Codex, a plain terminal and an IDE alike. `pre-merge-commit` is not
redundant: Git runs it *instead of* `pre-commit` for a merge and never falls
back, so without it a merge commit onto `main` walks straight through.

A project's own commit-time checks go in `.githooks/pre-commit.local`:
project-owned, never shipped or touched by a sync, run after the branch guard by
`pre-commit` and by `pre-merge-commit` (via `.githooks/run-local`), so for commits
and merge commits alike; a non-executable or dangling-symlink one refuses. Fast
checks only.
`variable-file-secrets`, run by `pre-commit` and `pre-merge-commit` after the
branch guard and `pre-commit.local`, refuses a staged Terraform variable file
holding a credential-shaped value, naming the file and line, never the value
(`docs/guards.md` § A credential-shaped value in a variable file).
Self-test, in oss-skeleton only (a project does not receive it): `bash .githooks/protected-branches.test.sh`.

Its server-side counterpart, which holds whatever the client, is `docs/guards.md`
§ Branch protection.

Known gaps, accepted: cherry-pick, rebase, fast-forward merge, and `--no-verify`
are not caught. A `reference-transaction` hook would catch them, and would also
block a plain `git pull` on `main`. Add it only if those paths become a real
problem.

## Claude Code — `.claude/hooks/`

The hooks `.claude/settings.json` registers here — with every module on,
`dangerous-actions-blocker.sh` on PreToolUse `Bash|Edit|Write` and
`block-secret-dump.py` on PreToolUse `Bash` (the guards module), and
`plan-challenge-gate.sh` on PreToolUse `ExitPlanMode` (the codex module) —
beside the `permissions.deny` rules that close `Read` on the same credential
paths.
`docs/guards.md` has what each blocks, what fails open, and the named gaps the
suite asserts; `docs/secret-dump-guard.md` has the secret-dump guard's.

**Three hooks, and that is the ceiling. Add one only if it blocks something or
decides something** — a hook runs a subprocess on every matching tool call, so
one that only prints is a tax on every call. Formatting belongs in `make lint`
or `.githooks/pre-commit.local`, where the pinned tool runs.

## The completeness target

**The guard's completeness target is what the allowlist auto-approves, and
nothing more** — a list you can finish, because you wrote the allowlist. Read
each rule by how it ends — a `:*` or ` *` rule is a prefix at a word boundary, a
rule with no wildcard an exact match, and none of them substrings — and remember
the matcher strips wrappers before matching; `docs/guards.md` has both, with the
measurement. Anything outside the target prompts a human, which is where an
irreducibly dangerous command belongs. **Say so rather than growing the
guard**: a guard that claims a surface it does not cover is worse than one with
a stated bound.

**Widen the write boundary with `ALLOWED_PATHS` in `.claude/settings.json`**,
not by editing the script.

## Codex — `.codex/rules/`

`.codex/rules/default.rules` mirrors the allowlist and the ask rules in `.claude/settings.json`:
the skeleton's rules between `# skeleton:begin` and `# skeleton:end`, which the
sync replaces, and the project's own below the end marker. **Keep the project's
half in step with its own `permissions.allow`** — a permission granted on one
side and not the other is a mystery stall for whichever agent lacks it. `.codex/` carries **no hooks**: a project-level
`.codex/hooks.json` is silently inert.
**The skeleton grants Codex no `rg` and no `git fetch` allow** (`--pre` and `--upload-pack` run a program, a `prefix_rule` cannot be exact, and nothing stands behind a Codex allow): in oss-skeleton, `.skeleton/codex-block.test.sh` pins the shipped rules by evaluating the commands. A project's own rules below the end marker are its own, and `allowlist-reach --check` does not judge them for `rg` or `git fetch` (it does judge tf-apply reach). The Codex mirror also omits `Bash(terraform init -backend=false)` and `Bash(tofu init -backend=false)`, a `prefix_rule` cannot be exact. An **unmarked** rules file keeps its old grants: the conversion keeps a retired skeleton line as the project's own, so delete it by hand.
