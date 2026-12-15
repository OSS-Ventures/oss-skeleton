# Effort, models and caps

Every effort verifies the decisive claims of every competing representative, even on agreement: all
claims covered, and at least one passed decisive check from a verifier other than the author (two distinct
at `max`).

Mirrors `EFFORTS` in [`bin/debate.py`](../bin/debate.py); `debate.py plan` is the
source of truth at run time. Effort scales breadth and verification, not rounds:
more independent proposals and checked evidence beat more argument.

| Effort | Explorers | Proposals (vendors) | Contest | Verification | Judges |
| ------ | --------- | ------------------- | ------- | ------------ | ------ |
| low | 0 | 2 (Opus, Codex) | 0 (no revisions) | decisive claims | 1 per order (2 total) |
| medium | 2 | 3 (Fable, Opus, Codex) | 1 round at most | ledger + decisive claims | 1 per order |
| high | 4 | 4 (Fable, Opus, Codex, Codex persona) | 1 round at most | ledger + decisive claims | 2 per order, one per vendor |
| max | 6 | 6 (Fable, Opus, Sonnet; 3 Codex personas) | 2 rounds, crux only | as high + a second verifier per decisive claim | 2 per order, one per vendor |

`max` is refused unless the human confirms (`plan --confirm`); with no way to ask,
do not run it.

## Hard caps (enforced by `packet`)

| Effort | max calls | max packet bytes | contest rounds |
| ------ | --------- | ---------------- | -------------- |
| low | 24 | 120000 | 0 |
| medium | 48 | 120000 | 1 |
| high | 90 | 120000 | 1 |
| max | 160 | 120000 | 2 |

A call is one packet built. When the call cap is hit, stop and report what exists.
There is no dollar cap: it cannot be enforced before the spend.

## Advisory estimate

`plan` prints `advisory_tokens`: expected calls times a flat 30000 tokens per call.
It is **advisory** — a rough average to size the run, never a limit and never a
measurement. The report states real usage only where the tools returned it, and
"unknown" otherwise.

## Model and effort per role (set on every call)

| Role | Claude agent | Model | Effort | Codex |
| ---- | ------------ | ----- | ------ | ----- |
| explorer | debate-explorer | sonnet | medium | not used |
| verifier | debate-explorer | sonnet (other family on request) | medium | re-runs read-only commands (repo topics) |
| proposer | debate-reasoner | per the plan roster | high | config model, fresh thread |
| debater | debate-reasoner | per the plan roster | high | config model |
| judge | debate-reasoner | opus (fable at max) | high | one judge per vendor at high and max |
| pre-mortem | debate-reasoner | the vendor that did not win | high | when the winner is Claude |
| writer | debate-reasoner | opus | medium | not used |

Codex runs the model the project's `.codex/config.toml` names, at reasoning effort `high` (which `codex-run
ask` sets), in a fresh thread per call: `codex-run` takes no per-call model. The roster therefore names the Codex
model by a designation (`codex-config`), never by an id. Record the Claude model asked for and the Codex run's
thread id as the **requested** and **observed** participation; never claim a Codex model the run did not report.

## Without Codex

Codex is dispatched only when the codex module is on and the `codex` CLI is installed and usable, that is on `PATH`,
accepted by `codex-run check` and with an executable launcher (`plan.json` `codex`).
Otherwise: `low` and `medium` run Claude-only, with the Claude roster below, and finish `degraded`
(`codex_unavailable_module_off`, `codex_unavailable_cli_absent`, `codex_unavailable_cli_unusable` or
`codex_unavailable_module_selection_unreadable`);
`high` and `max` refuse to start, because their contested pairs need a Codex judge on every order.

| Effort | Claude-only proposals | Judges | Pre-mortem |
| ------ | --------------------- | ------ | ---------- |
| low | 2 (Opus, Sonnet) | 1 per order, Claude | a Claude reasoner of the other model |
| medium | 2 (Fable, Opus) | 1 per order, Claude | a Claude reasoner of the other model |
