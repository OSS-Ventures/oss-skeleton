# The skeleton block of AGENTS.md has a 16,000-byte budget

The block loads in every session of every adopting project, which has a 16 KB
budget for everything it loads; the block used to take 22,000 bytes of it with
every module on, leaving § Project 10,768 bytes under the root budget.

## What changed

- `BLOCK_MAX` is 16000 in `.claude/bin/docs-check` and `.skeleton/render_docs.py`;
  `OUTSIDE_MAX` follows through its subtraction, 16768, and `ROOT_MAX` stays 32768.
- One rule per set of lines: no-commit-on-main and worktrees-under-worktrees, and
  explicit-staging and no-no-verify, each have their own lines. A features-suite case
  holds this for every rule marker.
- Pointers instead of restatements: § Gate points at § 7. Commit for the ready-time
  gate; § 9. PR points at § 1. Spec for the recap, and the `recap.py` lines moved
  under the recap rule.
- The reviewer is named once, in § Review cycle; the ECC lines, § Security,
  § Sub-agents and § Reviewer tiers point at it.
- The apply line no longer names one binary as the only forbidden one, and the
  terraform routing row gains `*.tofu`.
- § Codex keeps the duty to say the plan was not challenged, and claims nothing
  about whether the hook lets the plan through.
- Detail moved into the page each section already links: the post-deploy steps and
  the standing-instruction wording into the land skill (§ 10. Land in `.claude/skills/land/SKILL.md`), the lot
  review's inputs into `docs/standards.md` § Review budgets, and the ECC install and
  project start commands into `docs/instructions.md`.

## Final figure

15,996 bytes with every module on, from 21,998, measured with
`python3 -I .skeleton/agents-block compose --features "$(python3 -I .skeleton/features selected)" AGENTS.md | wc -c`.
A second pass compressed the non-ledger Conventions, Security and Naming bullets
to terse rule phrases (full wording in `docs/standards.md`), kept one pointer per
section into the same doc, and stripped bold from clauses that carry no rule
marker. The lot commit rule stays in step 2.

## Why 16,000

An adopting project's own 16 KB budget for everything loaded. The alternatives were
rejected: 22,000 (the status quo) leaves a project's § Project too little room, and
12,000 cuts below what the rule sentences and their pointers need with every module
on.
