# Instructions — reference

Which instruction file each agent loads, and when. `AGENTS.md` § Docs map points
here. A rule is only a rule for an agent that loaded it, so where a rule lives
is a decision with a cost on each client, and this page is the table that
decision is made against.

## Loader matrix

Floors: Claude Code 2.1.277 or later, which can read `AGENTS.md` natively, but only when no `CLAUDE.md` exists, so this repo keeps the `@AGENTS.md` pointer in `CLAUDE.md` and the root is loaded through it; Codex CLI, measured here
on 0.160.1.
Codex's floor is pinned by `.claude/bin/codex-run` (`docs/codex.md` § The launcher). <!-- module:codex -->

### Claude Code

| Source | When it loads |
| ------ | ------------- |
| `CLAUDE.md`, and what it `@`-imports | At launch, eagerly. The root `AGENTS.md` is eager here only through `CLAUDE.md`'s `@AGENTS.md` |
| A nested `CLAUDE.md` | On demand, once Claude reads or edits a file in that subdirectory |
| `.claude/rules/*.md` with a `paths:` list of globs | On demand, on a Read, Write or Edit of a matching file, so for a file being created it arrives with the write, too late to shape it. `paths` is the only frontmatter field read, and frontmatter that does not parse as YAML is ignored, the rule then loading at launch |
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

- A path rule is loaded by Claude only, and late: on a new file it arrives with
  the write. So the row in `AGENTS.md` § Before you touch a tree that names the
  file to read is for every agent, Claude included, to read before creating or
  changing anything in that tree. It is guidance, not loading, and it reaches
  Codex only while it sits within the bytes Codex reads, which is why that table
  is the first section of the skeleton block.
- A glob is matched against the path from the project root, so a sub-agent of a
  main-repo session writing `worktrees/<lot>/.github/…` misses `.github/**`.
  Every anchored pattern in a skeleton path rule has a `**/`-prefixed twin.
- A skill that calls Claude's `Agent` tool cannot run under Codex, so Codex
  gets its own short adapter in `.agents/skills`, never a byte copy.
- Whether to invoke a skill must be decidable before its body loads: the
  trigger criteria stay in the core or in the skill's description.

## Content type to place

| Content | Place |
| ------- | ----- |
| A safety or routing rule that applies to every task | The core, `AGENTS.md`, one line plus a pointer |
| A rule for one tree (Terraform, `.github/`, hooks) | The skeleton's: `.claude/rules/skeleton-<topic>.md` with `paths:`, plus a row in `AGENTS.md` § Before you touch a tree for every other agent. A project's own: `.claude/rules/<project>-*.md`, routed by a row of a `## Before you touch a tree`-style table inside `AGENTS.md` § Project — the one exception to everything project-specific living in § Project (§ Where project instructions go) |
| A safety rule that changes state, even in one tree (apply, a migration, a direct infrastructure write) | The core, one line plus a pointer to the path rule's detail |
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
| `override` | Optional: `overridable`, `locked`, or `-` (retired rows only). A seven-field row reads as `locked`; `rules.project.tsv` may omit the field (§ Overriding a rule) |

The canonical sentence carries the marker `<!-- rule:<id> -->` at the end of its
line or on the line before. A comma followed by a space belongs to a heading,
not to the list. A `retired` row keeps its id for the decision that retired it, and its marker must be gone. A tree with neither a ledger nor a marker skips these checks, and says so; markers without `.skeleton/rules.tsv` fail. A project adds its own rows in `.skeleton/rules.project.tsv`, seeded header-only, same format, ids unique across both files.

### What `docs-check` proves

It reads every instruction file, every doc and the ledger, so it is slow on a
large tree (it took about 90 seconds on one imported project's tree on 2026-10-20): run it with a Bash
timeout to match, not the two-minute default.

Run by `make harness`: every row has seven or eight fields, an eighth that is `overridable`, `locked` or `-` (`-` on a retired row only), and a known `delivery`; each id
is a marker exactly once across the scanned instruction files, in its owner and under the row's heading, never inside a code fence;
every marker has a row; the owner has the heading; every mirror, its heading,
and every enforcement file exists. The scan covers the root and nested
instruction files, `.claude/rules/`, `.claude/skills/`, `.agents/skills/` and
the agents, and a pointer written `<path> § <heading>` resolves only against
that file's headings. In the skeleton's source, and a template copy until its first sync, it also fails any
tracked file outside `.skeleton/maestro/` that names a project listed in the
clone's own list, `<git-common-dir>/info/downstream-names` (word match,
case-insensitive), which sits inside `.git` and is never committed. No list
prints `docs-check: no downstream-names list at <path>, the downstream-name check skipped`
(CI and outside contributors have none); an empty list fails, and so does a
tracked `.skeleton/downstream-names`. In a synced project — a tree with a `.skeleton/lock`,
which the skeleton and an unsynced template copy never have — only the
skeleton's own pointers are judged: those of the files `.skeleton/manifest`
marks owned, read through `owned-files --manifest`, and of `AGENTS.md`'s
skeleton block, so the project's own prose keeps its own heading convention;
it says so in one line. Headings still come from every scanned file. With a
lock but no manifest, or owned files it cannot list, it judges every file, and
says so. A known limit: the manifest owns whole directories (`.githooks/`,
`.claude/hooks/`, …), so a project's own file under one is still judged — the
check errs toward judging too much, never too little.

It also proves the path rules route. Every `.claude/rules/skeleton-*.md` opens
with a frontmatter block that parses as YAML and whose `paths:` is a non-empty
list of non-empty strings, block or flow; malformed YAML, an empty list, a
scalar, a missing key or a missing block fails. It parses with PyYAML and fails
closed without it. The table under `AGENTS.md` § Before you touch a tree, read
inside the skeleton block only so a project's own table of that heading in
§ Project is not it, has exactly one row per such file, each row naming exactly
one, and no row for a file that does not exist; a duplicate fails. That table ends within
the bytes Codex reads of `AGENTS.md`, counted from the top of the file so a long
§ Project counts: `project_doc_max_bytes`, 32768 unless `.codex/config.toml`
raises it at top level. Past it fails, naming the offset and the fix, and the
passing line reports the offset. A project's own `.claude/rules/<project>-*.md` is
exempt from all three.

In a project whose `.skeleton/project.json` turns modules off, a rule those
modules carry is not looked for, and fails if its marker is still in the
composed block; a mirror or enforcement file the sync withheld is not required.
In a composed tree that holds `.skeleton/agents-block` and the ledger, it runs
`overrides`: a refusal fails, naming each reason, and an id it prints is skipped
like a rule of an off module, failing if its marker is still in the block.
In the skeleton's own `AGENTS.md`, whose block carries every module's markup,
it also proves the markup: the regions parse and name only modules
`.skeleton/catalogue.json` holds, each rule marker sits in the module the
catalogue lists it under, the rule extents parse (flat, closed, inside one region), a row whose
`override` is `overridable` has a marker that opens an extent, and the routing row
of a module's path rule carries that module's tag, so the row leaves with the file. Only markup inside the
block makes a tree the skeleton's source: a composed block carries none, and a
template copy's § Project keeps the source's tags outside it.
In the source it also fails a shipped file whose backticked `docs/` reference
names a path `.skeleton/manifest` marks `skeleton-only`: the path exists here,
so the existence check passes, and it never reaches a synced project, where the
same check fails. A project's own records at that path are its own and are not
looked at.

### What it does not prove

Structure only. It shows a rule is where the ledger says, not that an agent
reads it, routes to it or obeys it: that is behaviour, and `make agents-eval`
measures it, outside the gate. A mirror naming an `AGENTS.md` heading passes on
the heading alone, so in a project that turned that heading's module off it
passes on the `Off in this project` stub, which carries no rule.

## Overriding a rule

A project replaces a rule of the block by its ledger id, in § Project, instead of
leaving the agent two rules that contradict each other. The field is
`- **Rule overrides**:`, then one indented bullet per rule, each
`` - `<rule-id>`: <the project's rule> ``; a line indented deeper, or one that is no
bullet, belongs to the entry above (a tab counts as four spaces); a blank line does
not end the field. A line of paragraph text on column 0 right after the head or an entry (a
hard-wrapped head, a wrapped tail) is a lazy continuation and the field goes on; any other
line not indented under the head (after a blank line, a thematic break, a `>` quote, an HTML
block, a fence) dedents, and from there every entry-shaped line is `malformed`, at any indent,
until the next field head or heading, except that once a prose paragraph stands after a blank
line, a column-0 list is an ordinary list of § Project. The lines of an HTML block (a comment,
`<details>`, `<pre>`, a block-level tag, through its end, which also comes with its list item: a
less-indented line ends it) are no entries; an opener four or more columns past its container's
content column is indented code, no HTML block. An example in a fence (backticks
or tildes, also one opened on a list-marker line such as `` - ```md ``) is not the
field, and a second field is refused as a `duplicate field`. A `Rule overrides` head
written `+`, `1.` or `1)` is no field the tools read, so it is refused as `malformed`. The field's own
text (`none`, a placeholder) is ignored. `.skeleton/agents-block overrides` reads
it and prints the ids; composition then drops each rule's extent, from the line
carrying its marker to the next `<!-- /rule -->` line, which is never printed.

It refuses, naming the file and the id, an entry that is `locked` (the ledger's
`override` field says so, or the row has none), `unknown` (no ledger row), `retired`,
a `duplicate`, `empty` (no rule text), or `malformed` (a list item at the entry
indent, whatever its marker, that is not `` - `<id>`: ``). Rows of the project's own `rules.project.tsv` read as
`unknown`: a project edits its own rule instead of overriding it.

What is overridable is the ledger's `override` column, which this page does not
list: the column is the one place a rule's status is decided. A rule a script or
hook enforces stays `locked`, since the script refuses the action whatever the
replacement text says. The exception is a rule whose guard is a human prompt (`tf-apply-only`: `permissions.ask` in `.claude/settings.json` and Codex `prompt`): the prompt stays whatever the replacement says, so it keeps guarding the apply (`docs/guards.md` § Infrastructure writes prompt).

The `Full-review doors` field only narrows the skeleton's doors; an override
replaces the rule. A rule § Project overrides by id replaces the skeleton's rule
wherever the skeleton restates it (block, skill, doc), and an override never widens
what a bound key's values allow. A skill or doc that restates an overridden rule is
not rewritten: the project's rule wins there.

## Which agents get what

`AGENTS.md` § Which agents this supports is the rule; the detail:

| Agent | Gets |
| ----- | ---- |
| **Claude Code** | Everything this project turned on. It is not on the agents.md list and reads `AGENTS.md` only through the one-line `CLAUDE.md` — verified on 2.1.231, so keep that pointer |
| **Codex** | Rules, Git hooks, `.codex/` permissions. No hooks: it resolves those through its plugin system, so a project-level `.codex/hooks.json` is silently inert |
| **Any other agents.md reader** | Rules and Git hooks. None of the `.claude/` guards |
| **Anything else** — Grok included, it is not on that list | Git hooks, because Git enforces those itself |

Sections marked `[Claude Code]` or `[Codex]` are tool-bound: an agent that is
neither skips them. Everything else applies — the gate, and of the pipeline, the
conventions, TDD and the infrastructure rules, whichever this project turned on.

## Where project instructions go

Single source of truth: an agent that does not read `AGENTS.md` gets none of
its rules. Never write project instructions anywhere but `AGENTS.md` § Project,
never inside the skeleton block: not in `CLAUDE.md`, not in `.codex/AGENTS.md`,
not in `GEMINI.md`, which are one-line pointers or nothing. The one exception is
a project's own tree-scoped rules in `.claude/rules/<project>-*.md`, each routed
by a row of a `## Before you touch a tree`-style table inside § Project.

Update `AGENTS.md` in the code's commit when a change affects how agents work;
in a project, only § Project, since the block arrives through `.skeleton/sync`.

## The docs, one line each

`AGENTS.md` § Docs map points here.

| Doc | Covers |
| --- | ------ |
| `docs/pipeline.md` | Why the pipeline, the gate, TDD, the conventions, the sub-agent split and the review cycle have the shape they do, and the full gate target table |
| `docs/standards.md` | The detail behind the review cycle and its budgets, the reviewer tiers, the conventions, TDD and the security checklist |
| `docs/review-gate.md` | When a finding is real, for the diff reviewer and the code audit: the pre-report gate, zero findings is a valid review, convention or preference; it ships with no module |
| `docs/codex.md` | Codex CLI behaviour, the launcher's contract, the plan gate's three legs | <!-- module:codex -->
| `docs/agents-eval.md` | The behavioural eval of Claude Code and Codex on the critical rules: what `make agents-eval` runs, how a run is graded, what its results mean | <!-- module:agents-eval -->
| `docs/instructions.md` | Which instruction file each agent loads and when, where each kind of rule belongs, what the rule ledger `.skeleton/rules.tsv` proves, and how a project overrides a rule |
| `docs/guards.md` | How the three guard layers work, what the permission matcher actually matches, the named gaps |
| `docs/secret-dump-guard.md` | The hook that refuses a command printing a credential file | <!-- module:guards -->
| `docs/lots.md` | Planning in lots, the lot brief, worktrees and isolation, building and reviewing a wave, the cleanup; the `make lot` hook contract and a worked Postgres-per-lot example |
| `docs/agent-loop.md` | Maestro and the held config (`.maestro.yml` is a skeleton-only template): the one source of the path lists, the write boundary, append-only migration directories, epic mode, what a project sets, what Maestro refuses, drafts and waits on, no file holds, and skipping CI on Maestro's gate, closing issues after a merge, upgrading off the retired `agent:go` lane |
| `docs/release-tags.md` | The release-tags module: the three tag kinds, the `release_tags` block and the job names it takes, what a tag runs, `ci-tag`, a deploy that waits for a green tag, warming the cache, the tag rulesets to set first, the tags-only mode, its merge lock and its adoption, what is unproven | <!-- module:release-tags -->
| `docs/sync.md` | What `.skeleton/sync` writes and refuses, the lock, what `--check` holds, modules, the `.gitignore` block, retiring a file, the bounds, importing into an existing project |
| `docs/project-json.md` | `.skeleton/project.json` field by field, and the CI reference: shards, cheaper pull request runs, the gate's caches, the `AGENTS.md` ceilings, delivery sizes |
| `docs/terraform.md` | How `tf-apply` works, what it refuses, what Terraform covers on its own, and the cleartext plans it keeps and reaps | <!-- module:terraform -->

The skeleton's own decision history — what was tried, what replaced it, why —
lives in the skeleton repository and is never synced; a project's own decisions
directory stays its own. A decision that cost something to learn goes in a
decisions doc, never into a paragraph in `AGENTS.md` explaining what an earlier
version got wrong. **A log every pull request appends to is one file per
entry**, in a directory whose listing is the index: one shared file conflicts on
every pair of concurrent pull requests, and GitHub's server-side merge ignores
`merge=union`. For a framework whose docs are large and version-sensitive, link
its docs index under `AGENTS.md` § Project libraries and search it before the
task, rather than trusting recall.

## Installing ECC

`AGENTS.md` § Install ECC points here. ECC is the human's to install, per
machine, never an agent's step: `npx ecc-universal setup`, from the official
repository or npm package only, by one method. Keep one rules directory: this
file wins over ECC's rules. A clone's first agent file needs `/reload-skills`
or a new session. This repo's reviewer is `oss-reviewer`, never ECC's
`code-reviewer` in its place.

## Starting a project

`AGENTS.md` § Setup points here. Start a project from a template copy, not a
clone: `gh repo create <org>/<name> --template OSS-Ventures/oss-skeleton
--private --clone`, then `cd <name>` and `git config core.hooksPath .githooks`
once per clone, first. `/skeleton-sync` follows, merged, then `make doctor`
(`docs/sync.md`).

## Mirroring a convention

A convention change is mirrored where it is enforced. In the skeleton, into
`.claude/agents/` (the reviewer's checklist) and into any guard that already
enforces it, in the same commit, so the reviewer and the guard never enforce an
older rule than `AGENTS.md` states — never a new hook for it
(`.claude/rules/skeleton-hooks.md`). In a project, a convention of its own lives
in § Project; a mirror into the skeleton's agents goes upstream, since
`.claude/agents/` and `.claude/hooks/` are skeleton-owned. The block in
`AGENTS.md` is the skeleton's: a change to it is made in oss-skeleton and arrives
through `.skeleton/sync`.

## Who reads `AGENTS.md`, and why it stays lean

`make harness` runs `docs-check`, which holds three byte budgets, because Codex
reads only the first 32 768 bytes of the root `AGENTS.md` and drops the rest
silently (§ Loader matrix). `BLOCK_MAX` (16 000) bounds the skeleton block
composed with every module on: in the skeleton's source `docs-check` composes it
through `.skeleton/agents-block compose`, and a compose failure fails the check
closed; in a composed tree it measures the block as it stands. `ROOT_MAX`
(32 768) bounds the whole root file, and `OUTSIDE_MAX` bounds the bytes outside
the markers, § Project in a project: it is `ROOT_MAX - BLOCK_MAX` (16 768), the
room the root file leaves once the block is at its own budget, so no byte of the
root file is reserved for nobody. The subtraction is spelled as two named
mirrors, one per consumer: in `.skeleton/render_docs.py` (`DEFAULT_OUTSIDE_MAX`),
which the sync reads, and over `docs-check`'s own literals, which it applies on
every run; the render test pins them equal. Each failure names its budget, the
bytes and the fix. The root budget is unchanged: this hands the outside budget
room that no budget used, and raising a limit is never the fix: move detail into the docs or skills the
section links. The signed `docs_check` exception that once raised `OUTSIDE_MAX` and `ROOT_MAX` is retired, and a `project.json`
still holding it is refused by name (`docs/project-json.md` § The `AGENTS.md` ceilings).

`docs-check` also sizes what each agent reads beyond the root file
(`.claude/bin/instruction-sizes.py`): Codex's one byte budget along the chain
root to directory, on-demand files (path rules, nested `CLAUDE.md` and
`AGENTS.md`, with `@imports`) over 40 000 characters or 200 lines, and a nested
`AGENTS.md` no sibling `CLAUDE.md` imports. **These block by default**: each
finding is a `FAIL`. `INSTRUCTION_CHECKS_ENFORCE=0`, a constant in `docs-check`
edited only in a scratch copy for a run of your own, turns them into `WARN`
lines, but `docs-check` is skeleton-owned, so a project cannot hold
that value in its own copy, and no exception covers these checks: trim the
file or the import instead, or, where the Codex chain legitimately needs more,
raise `project_doc_max_bytes` in the project's own seeded `.codex/config.toml`
(that is the value Codex reads, and the chain check follows it).

The same reader holds the skeleton's own skills to one more rule, blocking the
same way: **every skeleton-owned `SKILL.md`**, under `.claude/skills/` and the
Codex adapters under `.agents/skills/`, carries an `**Unattended run:**` line
before its first `## ` heading and says "unattended run" in its description
(`docs/agent-loop.md` § Unattended runs), and a description of at most 1024
characters (a folded one measured joined). Ownership is
`.github/scripts/owned-files --manifest`, so a project's own skills are never
judged; when that listing cannot be had the reader says so and judges nothing,
which `docs-check` reports as a `FAIL`. Under `INSTRUCTION_CHECKS_ENFORCE=0` its
findings are counted in the "instruction-size" warnings line like the others.

The size checks leave out two sets of directories. `node_modules`, `vendor`, `.venv` and
`.git` are skipped at any depth, and `worktrees`, `build`, `dist` and `target`
only as the first path segment (so `tools/build/` is checked); neither set
applies under `.claude/` or `.codex/`. A third-party tree under another name,
such as `third_party/` or `external/`, is not skipped: untrack or ignore it. The
pointer and path checks of `docs-check` (items 1 to 4: referenced files, dangling pointers, documented scripts, rule markers) still read a tracked
vendored instruction file, which the skip lists above do not reach: untrack or
ignore such a tree too.

`AGENTS.md` is a cross-tool
convention — [agents.md](https://agents.md) lists Codex, Cursor, Gemini CLI,
Copilot's coding agent, Devin, Zed, Aider, Amp, Jules, Windsurf, opencode, goose,
Junie and others as reading it natively.

A decision that cost something to learn goes in a decisions doc, never into
`AGENTS.md`, which the next two sentences call this file. This file tells an
agent what to do; a reader who wants to know why a rule has its shape goes there.
That split is what keeps this file readable as it accumulates rules.
