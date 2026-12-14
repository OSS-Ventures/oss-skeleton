# A project overrides a rule of the block by its ledger id

A project that adopts the skeleton sometimes needs its own version of a rule in
the instructions block, and an agent that reads two rules that contradict each
other follows neither. The sync needed one way to replace a rule, and a way to
keep a guard from being replaced.

## What changed

- **D1.** A project overrides a block rule by its ledger id, in § Project's field
  `Rule overrides`: indented bullets `` - `<rule-id>`: <the project's rule> ``.
  Composition drops that rule from the block, so the agent reads the project's
  rule alone.
- **D2, D18, D31, D34.** The guards stay locked, and the sync and `docs-check`
  refuse an override of a locked rule. A rule a script or a hook enforces stays
  locked whatever the replacement text says: the script still refuses the action,
  so a replacement that allows it would tell the agent something the repository
  contradicts, and an agent that trusts the text hits the refusal mid-task.
- **D9.** The extent grammar. A rule extent runs from the line that carries the
  rule marker to the next whole line `<!-- /rule -->`, inside the block only.
  A marker opens an extent only when a close line follows it before the next rule marker, so a guard's marker between two extents stays a plain marker. Extents are flat and sit in one module region; a close line is never composed.
  Composition drops a named extent whole, with no stub.
- **D12.** The ledger gains an optional eighth field, `override`: `overridable`,
  `locked`, or `-` on a retired row. A row without it reads as `locked`, so a
  rule is overridable only by a row that says so.
- **D13.** What is overridable is the ledger's own column, never a list in prose:
  the column is the one place a rule's status is decided, and it moves with the row.
- **D26.** A rule § Project overrides by id replaces the skeleton's rule wherever
  the skeleton restates it (block, skill, doc), and an override never widens what
  a bound key's values allow. The skill and the doc are not rewritten per project:
  the sentence tells the agent which text wins.

## Rejected

- **A closed list of settings** a project may change: every new knob is a
  skeleton release, and a rule that fits no knob cannot be changed at all.
- **A prose-only field** with no id: nothing can check it, so a typo overrides
  nothing and the block keeps the rule the project meant to drop.
- **Everything overridable**: it lets a project turn off the guards that protect
  `main`, secrets and infrastructure with one line of prose.

## Inert on arrival

No ledger row carries the eighth field, so every override is refused and every
composition is unchanged: the all-on block is 15,996 bytes before and after,
measured with
`python3 -I .skeleton/agents-block compose --features "$(python3 -I .skeleton/features selected)" AGENTS.md | wc -c`.
