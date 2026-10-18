# Instructions — reference

Which instruction file each agent loads, and when. `AGENTS.md` § Docs map points
here. A rule is only a rule for an agent that loaded it, so where a rule lives
is a decision with a cost on each client, and this page is the table that
decision is made against.

## Loader matrix

Floors: Claude Code 2.1.277 or later, which can read `AGENTS.md` natively, but only when no `CLAUDE.md` exists, so this repo keeps the `@AGENTS.md` pointer in `CLAUDE.md` and the root is loaded through it; Codex CLI as
`.claude/bin/codex-run` pins it (`docs/codex.md` § The launcher), measured here
on 0.160.1.

### Claude Code

| Source | When it loads |
| ------ | ------------- |
| `CLAUDE.md`, and what it `@`-imports | At launch, eagerly. The root `AGENTS.md` is eager here only through `CLAUDE.md`'s `@AGENTS.md` |
| A nested `CLAUDE.md` | On demand, once Claude reads or edits a file in that subdirectory |
| `.claude/rules/*.md` with a `paths:` list of globs | On demand, on a Read, Write or Edit of a matching file. `paths` is the only frontmatter field read |
| `.claude/rules/*.md` with no `paths:` | At launch, like `CLAUDE.md` |
| A nested `AGENTS.md` | Not loaded while a `CLAUDE.md` exists, in default mode |
| A skill | Its description (with `when_to_use`, at most 1,536 characters) is in context until the skill is invoked; the body loads on invocation. Keep `SKILL.md` under 500 lines |
| A subagent's own file | When the subagent runs. A custom subagent also gets the project `CLAUDE.md`; Explore and Plan do not |

Sources: https://code.claude.com/docs/en/memory, `/skills` and `/sub-agents`.

### Codex CLI

| Source | When it loads |
| ------ | ------------- |
| `AGENTS.md` from the project root down to the launch cwd | Once per run, cumulative up to `project_doc_max_bytes` (default 32768). The tail is truncated: the root is kept, deeper files are cut first |
| `AGENTS.override.md` | Wins over `AGENTS.md` in its own directory |
| Imports, and a nested file outside the launch path | Never: there is no `@` import and no on-demand nested loading |
| `.claude/rules/` | Ignored |
| `.agents/skills/<name>/SKILL.md` | Progressive disclosure: the description first, the body when used |

Sources: openai/codex `codex-rs/core/src/agents_md.rs` and the defaults in
`codex-rs/config`; https://learn.chatgpt.com/docs/agent-configuration/agents-md.

### What follows

- A path rule reaches Claude only. For Codex, the core line that names the file
  to read before touching that tree is guidance the agent may follow, not
  loading.
- A skill that calls Claude's `Agent` tool cannot run under Codex, so Codex
  gets its own short adapter in `.agents/skills`, never a byte copy.
- Whether to invoke a skill must be decidable before its body loads: the
  trigger criteria stay in the core or in the skill's description.

## Content type to place

| Content | Place |
| ------- | ----- |
| A safety or routing rule that applies to every task | The core, `AGENTS.md`, one line plus a pointer |
| A rule for one tree (Terraform, `.github/`, hooks, `.skeleton/`, migrations) | `.claude/rules/<topic>.md` with `paths:`, plus a core line naming the file for Codex |
| A procedure with steps | A skill body; the trigger stays in the description |
| Reference and history | `docs/` |
| A rule a script or hook enforces | Stated once in its owner, with the enforcing file named in the ledger |

## The rule ledger

`.skeleton/rules.tsv` lists the rules that must not go missing or drift as text
moves between those places. Tab separated, one header line, then one row per
rule:

| Field | Holds |
| ----- | ----- |
| `id` | Kebab-case, unique |
| `owner` | The repo-relative file holding the canonical sentence, one of the files `docs-check` scans (`AGENTS.md`, `README.md`, `docs/*.md` and `docs/*/*.md`, `.claude/agents/*.md`, `.claude/skills/*/*.md`, `.claude/rules/*.md`, `.agents/skills/*/*.md`, a nested `AGENTS.md` or `CLAUDE.md`, and the script files its `FILES` lists); a marker in any other file is not found |
| `heading` | The text of the `#` to `####` heading in the owner the rule sits under |
| `delivery` | `core`, `path-rule`, `skill`, `doc` or `retired` |
| `trigger` | When it applies, or `always`; for `retired`, a `docs/` path or `decision:<text>` naming why |
| `mirrors` | Comma-separated files, each optionally followed by the `§` sign and a heading in it, or `-` |
| `enforcement` | Comma-separated files that enforce it, or `-` |

The canonical sentence carries the marker `<!-- rule:<id> -->` at the end of its
line or on the line before. A comma followed by a space belongs to a heading,
not to the list. A `retired` row keeps its id for the decision that retired it, and its marker must be gone. A tree with neither a ledger nor a marker skips these checks, and says so; markers without `.skeleton/rules.tsv` fail. A project adds its own rows in `.skeleton/rules.project.tsv`, seeded header-only, same format, ids unique across both files.

### What `docs-check` proves

Run by `make harness`: every row has seven fields and a known `delivery`; each id
is a marker exactly once across the scanned instruction files, in its owner and under the row's heading, never inside a code fence;
every marker has a row; the owner has the heading; every mirror, its heading,
and every enforcement file exists. The scan covers the root and nested
instruction files, `.claude/rules/`, `.claude/skills/`, `.agents/skills/` and
the agents, and a pointer written `<path> § <heading>` resolves only against
that file's headings.

### What it does not prove

Structure only. It shows a rule is where the ledger says, not that an agent
reads it, routes to it or obeys it: that is behaviour, and `make agents-eval`
measures it, outside the gate.

## Who reads `AGENTS.md`, and why it stays lean

`AGENTS.md` is a cross-tool
convention — [agents.md](https://agents.md) lists Codex, Cursor, Gemini CLI,
Copilot's coding agent, Devin, Zed, Aider, Amp, Jules, Windsurf, opencode, goose,
Junie and others as reading it natively.

A decision that cost something to learn goes in a decisions doc, never into
`AGENTS.md`, which the next two sentences call this file. This file tells an
agent what to do; a reader who wants to know why a rule has its shape goes there.
That split is what keeps this file readable as it accumulates rules.
