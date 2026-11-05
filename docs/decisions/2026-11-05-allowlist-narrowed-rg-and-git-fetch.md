# The allowlist drops `Bash(rg:*)` and narrows `git fetch` to exact forms

Two prefix grants in `.claude/settings.json` auto-approved an option that runs a
program: `rg --pre <script>` (and `--hostname-bin`) and `git fetch
--upload-pack=<cmd>`. The hooks blocked both, but a hook is a speed bump and the
allowlist is the boundary (the floor section of `docs/guards.md`).

## What was decided

- `Bash(rg:*)` is removed. Claude Code has its own Grep tool, so the grant bought
  nothing it needs.
- `Bash(git fetch:*)` is replaced by the exact entries `Bash(git fetch)` and
  `Bash(git fetch origin)`, the only forms the skeleton's docs and skills use
  (`grep -rn "git fetch" docs/*.md .claude/skills/*/SKILL.md`: bare `git fetch`).
  Any other fetch, `--all`, `--prune` or a named remote, prompts.
- Both old entries are named in `retired.allow` of `.skeleton/required-settings.json`,
  so `settings-merge` removes them from a project that synced earlier, when it
  holds them exactly; a project's own wider entry is its own.
- The blocks of `--pre`, `--hostname-bin`, `--upload-pack` and their kin in the
  hooks are untouched: defence in depth, and still tested.
- `.codex/rules/default.rules` drops its `rg` and `git fetch` allow rules too.
  Codex has no hook behind them and a `prefix_rule` cannot be exact (the same
  reason it grants no `init`), so both prompt. `.skeleton/codex-block` drops the
  old lines from a synced project's block with its printed notice; they are
  allow lines, not guards, so nothing is refused. The block is pinned by
  `.skeleton/codex-block.test.sh`, which evaluates `rg --pre`, `rg --hostname-bin`,
  `git fetch --upload-pack`, `git fetch` and `git fetch origin` against the rules
  with the repo's own evaluator (`PY_LOAD_RULES` in `.claude/bin/allowlist-reach`)
  and requires no allow, over the whole file in the skeleton itself and over the
  block in a project; fixtures of five shapes a naive reading of the pattern would
  miss must fail it. `allowlist-reach --check` deliberately does not judge a
  project's own rules for `rg` or `git fetch`, and an unmarked rules file keeps
  its old grants until the project deletes them by hand. The Codex mirror also
  omits `Bash(terraform init -backend=false)`, for the same exactness reason. This reverses the archive entry in `docs/decisions.md` that widened
  `git fetch` to a prefix and let the hook carry the risk (§ `Bash(git fetch:*)`
  opened arbitrary execution, and the guard closed it).

## Consequence

The probe table in `docs/guards.md` now reports none of its forms as
auto-approved; `.claude/bin/allowlist-reach.test.sh` pins that on the top-level
`permissions.allow` of `.skeleton/required-settings.json` (not the project's
`.claude/settings.json`, and not `modules.*.permissions.allow`), and keeps
`git fetch` and `git fetch origin` allowed.
