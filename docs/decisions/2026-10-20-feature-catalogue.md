# A project chooses the skeleton's modules, and turning one off only removes

Every project got the whole skeleton: every rule in the AGENTS block, every
skill and agent, every hook and allow entry. A project that has no Terraform, runs no
Maestro, or does not use Codex still paid for their rules in each agent's context, and its
agents followed rules about tools it did not have.

## What was decided

The skeleton's surface is cut into modules, declared in `.skeleton/catalogue.json`:
fifteen asked modules plus `core`, which is never asked. Each module has a French
question, a cost and a benefit, a default, and the modules it requires. A project
records its answers in `.skeleton/project.json` `features` (schema v3; the key is
optional, and its absence means every module on). The sync asks while an answer
is missing and writes nothing until it has one. `/skeleton-sync` asks the questions,
pre-filled from what the project already holds.

Turning a module off acts only through side effects:

- **its AGENTS text is composed out.** Regions (`<!-- module:EXPR -->` … `<!-- /module -->`)
  and trailing line tags in the skeleton's `AGENTS.md`, EXPR `!?slug(+!?slug)*` ANDed,
  a tag inside a region ANDed with the region. A dropped heading leaves a one-line
  stub, so pointers to it still resolve;
- **its hooks and allow entries leave `.claude/settings.json`** (`settings-merge --features`);
- **its make targets refuse, and its doctor lines and harness suites drop**;
- **its active owned files are withheld:** the skills, agents and path rules a client
  loads. A file the lock proves unchanged, or that holds a skeleton commit's bytes,
  is deleted only with `--retire module-<slug>`. A file the project edited, or a
  project's own file under an active path, refuses the off.

Support code, tests and docs keep shipping, dormant. A seeded or merged file is
never deleted, and no sync requires deleting one.

## Why this shape

- **Side effects only, no grammar change to the manifest.** Module ownership is a sidecar
  (`files`, `active`) applied to the manifest's paths after expansion. Every reader of
  the manifest stays as it was.
- **Withhold what a client loads, ship the rest.** A skill or path rule left in
  place is loaded as if its module were on. A support script nobody calls costs nothing.
- **Seeded and merged files are the project's.** Deleting one to turn a module off
  would destroy the project's own content, so the rule has no exception.
- **One reader per derivation.** `.skeleton/features` answers what is on, what is
  withheld, which suites run and which rules are off. The sync, `skeleton.mk`,
  docs-check and settings-merge ask it rather than re-deriving.
- **Every module on is today.** A project synced with every module on gets the same
  settings, `.gitignore`, `gate.yml` and Codex rules as one synced before this change,
  with the same `make doctor` and `make harness` outcomes. That was measured before landing.

## What it costs

- **`.codex/rules/default.rules` is not filtered.** It stays merged whatever the
  selection. With terraform off, Codex still allows the Terraform commands Claude now
  prompts for. Filtering a merged file was left out of v1.
- **The source AGENTS.md carries markup projects never see.** On this change's
  branch the skeleton block was 80,688 bytes, and 77,219 once composed with every
  module on: 3,469 bytes of markers, stripped by composition. The block measure is
  `awk '/<!-- skeleton:begin/{f=1} f{print} /<!-- skeleton:end -->/{f=0}' AGENTS.md | wc -c`;
  the composed one is `.skeleton/agents-block compose --features "<every slug>" AGENTS.md | wc -c`.
- **An off module's workflows are withheld like its skills.** Off means no active
  effect, and a workflow GitHub runs is one: the preview workflows ran whenever
  `vars.PREVIEW_ENABLED` was `true`, and `close-done-issues.yml` after every merge,
  whatever `previews` and `pipeline` said. They are active files now, with the scripts
  only they call (`.github/scripts/preview-*`, `.github/agent-close-done-issues*`), so
  those scripts' suites drop with them; both modules went to `rev` 2.
- **A template copy's § Project keeps the source's line tags.** The sync never writes
  § Project, so it lists them after the first sync, for the project to delete.
- **`rev` is bumped by hand.** `meaning` hashes each module's `describe` projection,
  so the tests force a decision on any change to a module but never make it.
- **The real composition is gated by profiles run by hand.** `make catalogue-profiles`
  syncs each profile into a fresh project and runs its harness and doctor: all on,
  the defaults, core alone, each module with what it requires, and a template copy.
  It runs outside `make all`, one profile after another; running all of them at once ran the
  host out of processes.

## The byte budgets

- **Codex reads the first 32,768 bytes of the root `AGENTS.md` and drops the rest
  silently.** With every module on, the composed block measured 51,063 bytes on the
  wave-2 tree (10a304f, `.skeleton/agents-block compose --features "<every slug>"
  AGENTS.md | wc -c`). So `docs-check` holds three budgets: the composed all-on
  block at most 24,000 bytes, the bytes outside the markers at most 8,000, the whole
  file at most 32,768. The remedy is moving detail into the docs and skills the block
  links, never raising a limit. Seeding a larger Codex `project_doc_max_bytes` was
  rejected by the owner as a stopgap.
- **Cutting drops rules silently.** In wave 3, five of the six lots that cut the
  block changed or dropped a rule whose only text was the sentence they cut (the post-deploy wait on the named
  environment, ECC as the human's install, a sub-agent's own commit, Maestro's review
  not counting); the lot reviews put each back. A cut is reviewed like code.
- **A module's meaning counts the lines tagged for it inside another module's
  region.** Composition keeps such a line only when the region and the tag both
  hold, so it is part of both modules; before this, editing one changed only the
  enclosing module's hash.
