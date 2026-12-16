# Schemas

Every agent output is one fenced `json` block; `debate.py ingest` takes the **last**
such block in the raw reply and keeps the raw text under `raw/`.

## fact (`--kind fact`, an object or a list)

```json
{"id": "f1", "text": "atomic claim",
 "provenance": {"kind": "file_line | url_quote | command", "ref": "path:line | URL | command", "quote": "exact quote", "output": "command output"},
 "status": "unchecked | verified | refuted | unverifiable",
 "found_by": "explorer name", "verified_by": "a different agent (required once checked: verified, refuted or unverifiable)", "flagged": false}
```

An explorer reply (unchecked facts) is ingested with `--reader <explorer>`: the reader is the finder, so
`found_by` is set from it (a contradicting one is refused) and the id must start with `<reader>-`.

Provenance: `ref` is a non-blank string; `url_quote` needs a non-blank `quote`; `file_line` needs a
`ref` of the form `path:line` or `path:start-end` and a non-blank `quote`; `command` needs a non-blank
`output` (or `quote`). `verified_by` is refused on an `unchecked` fact. A verdict (verified, refuted,
unverifiable) is ingested with `--reader <name>`: the reader must have a verifier packet
(`packet --role verifier`, recorded as `_verifier` in `packets/<name>.labels.json`) and becomes
`verified_by`; a contradicting stated `verified_by` is refused. The verdict's fact must have been in that
packet (`--include ledger.json`) with the same text, provenance and `found_by`: a fact not dispatched to the
reader, a brand-new one included, is refused. `flagged` must be a bool; once true a verdict cannot clear it.

A checked fact is never re-ingested as `unchecked` (refused), and a differing verdict from a different
verifier is refused as a conflict, leaving the ledger untouched: the orchestrator decides. The same verdict from
another verifier keeps the first `verified_by`. A verifier packet records a `packet_id` (printed by `packet`, in
`_verifier`) and its owed facts and claim handles; the reader's next verifier packet is refused until all are
answered (a new reader abandons one), and `ingest --packet <packet_id>` refuses a reply for a superseded dispatch.

Re-ingesting a fact with the same id replaces it only as a verification update: text,
provenance and `found_by` must be unchanged (only status, `verified_by`, notes move);
an id that names a different fact is refused. Prefix explorer ids with the explorer's
name (`<reader>-fN`, e.g. `ex1-f3`) so two explorers never collide. Ids are structural: packets
scrub names from free text but never from a fact `id` or a claim's `fact_ids`. `found_by` and
`verified_by` are at least 3 characters.

## proposal (`--kind proposal --id P --author A --model M --vendor claude|codex [--revises P0]`)

Proposal ids are lowercased on ingest (`P1` is `p1`), so an id can never alias another by case. `--revises` is required once the initial tally exists (the revised proposal of the same
author and vendor, naming a valid proposal that descends from the frozen tally) and refused before it. It is
accepted only while a debater packet (`packet --role debater --round N`) dispatched to that participant for
the current round awaits its answer, and refused at an effort with no contest round; a participant cannot be
dispatched a round it already completed (`rounds.json`). Author and model are at least 3 characters.

```json
{"position": "one sentence",
 "claims": [{"text": "...", "fact_ids": ["f1"], "reasoning": "..."}],
 "assumptions": ["..."], "risks": ["..."], "confidence": 0.0}
```

Only these keys are kept (`position`, `claims` with `text`, `fact_ids` and `reasoning`, `assumptions`, `risks`,
`confidence`); any other key is dropped at ingest. Every id in `fact_ids` must be in the ledger, or the proposal is
invalid. `ledger` is a reserved proposal id (a file of that name is read as the fact ledger).

Invalid or unparsable output is kept raw, recorded `valid: false` and excluded from
the vote; earlier valid outputs stay eligible.

## cluster file (`tally --clusters FILE`, plain JSON)

```json
{"clusters": [{"id": "c1", "representative": "p1", "summary": "..."}],
 "assignments": [{"proposal": "p1", "cluster": "c1", "rationale": "why this belongs"}]}
```

A rationale must be a non-blank string (null, booleans, numbers and collections are refused). The initial vote's agreement is carried to the final tally by cluster **membership** (through each
participant's revision), never by reusing a cluster id. Every valid proposal appears exactly once, each with a non-empty rationale. The
first tally is frozen as `tally.json`; a later one lands in `tally_final.json` and
drives `decide`.

## decisive check (`--kind decisive`, an object or a list)

```json
{"handle": "A.1-3fa9c2d1", "claim": "optional: the claim text as the packet displayed it", "passed": true}
```

Ingest with `--reader <name>` (a reader with a verifier packet built with `--claims`): the verifier is that
reader (a stated `verifier` that differs is refused); at `max` two distinct readers are the two verifiers.
The packet shows each claim of a claim set with a handle (`"A.1-3fa9c2d1"`: label letter, position and a nonce per dispatch, so a reply to an earlier
packet never binds to a later one); `handle` must be
one dispatched to that reader (recorded in `_verifier.dispatched`, with `_verifier.claim_sets` mapping label to
proposal id). `claim` and `proposal` (id or label) are optional and, when given, must match what the packet
showed for the handle; a handle answered twice in one reply is refused as ambiguous. A list is validated
all-or-nothing: one bad check stores none.

A claim is **covered** when it cites a `verified` fact whose `verified_by` is not the proposal's author, or
has passed checks bound to its exact text. A proposal is verified only when every claim is covered **and** it
has at least one passed decisive check from a verifier other than its author (two distinct at `max`); checks
are per proposal id: a revision needs fresh ones. At `max` each claim that rests on checks (grouped by claim
text) needs passed checks from two distinct verifiers.

## judgement (`--kind judgement`)

```json
{"winner": "p1 | p2 | tie", "rationale": "..."}
```

Ingest with `--reader <name>`: `pair`, `order`, the judge's identity (the reader name) and
`vendor` come from the judge packet (`packet --role judge --reader <name> --vendor
claude|codex --order AB|BA --brief --include ledger.json proposals/x.json proposals/y.json`,
AB shows the lower-sorted id first), recorded under `_judge` in
`packets/<name>.labels.json` with a hash of the ledger and decisive checks (a judgement on evidence that has
changed since is ignored and owed again); a stated `judge`, `vendor`, `pair` or `order` that
contradicts it is refused, and the model need not write them. A judge packet is refused
unless it carries the brief and the ledger, and a reader's next judge packet is refused
until the previous one's judgement is ingested (one judgement per packet). Winner ids are de-anonymised by the orchestrator from the packet's labels
before ingest. A judge never authored a proposal and never judges the same pair in both
orders; `judge` is at least 3 characters.

## flip (`--kind flip`)

```json
{"proposal": "p1", "author": "the debater", "kind": "new_evidence | reasoning_correction", "detail": "what changed and why"}
```

`author` is required (refused without it): the judge-independence check reads it; `ingest --kind debater` fills it.

## debater reply (`--kind debater --id NEW --revises P0 --author A --model M --vendor claude|codex`)

```json
{"proposal": {"position": "...", "claims": [], "assumptions": [], "risks": [], "confidence": 0.0},
 "flip": {"kind": "new_evidence | reasoning_correction", "detail": "what changed and why"}}
```

`flip` is `null` when the position did not change. The revised proposal (rules as for
`--kind proposal`, including `--revises`) and the flip are validated and persisted
together, the flip with `proposal` set to the new id and `author` to `--author`; an
invalid flip makes the whole reply invalid and nothing is persisted but the raw text.

## manifest and run files

`manifest.json` (run id, effort), `plan.json` (roster, caps, advisory estimate),
`authors.json` (proposal id to author, model, vendor: never put in a packet),
`identities.json` (finder, verifier and judge names, scrubbed like authors),
`revisions.json` (revised proposal id to its original participant),
`rounds.json` (debater rounds dispatched and completed, per participant),
`ingest.json`, `ledger.json`, `decisive.json` and `flips.jsonl` (both created empty by `init`), `judgements/`,
`tally.json`, `decision.json`, `terminal.json`, and the `COMPLETE` marker `finish`
writes last.
