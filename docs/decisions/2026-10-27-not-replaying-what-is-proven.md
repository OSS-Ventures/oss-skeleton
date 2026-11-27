# CI does not replay what a proof already covers

Every push to a pull request and every merge to the default branch ran the whole
gate, drafts included, on a tree the same project had already tested: the pull
request's run, then the push of its merge, then a second review cycle's run of the
same head. Billed minutes grew with the number of pushes, not with the amount of
change, and a skeleton copied into every project multiplied it.

## What was decided

One change adds the keys of `docs/project-json.md` § `project.json`, field by field, under
`gate`, each off by default and each rendered into `gate.yml`: `skip_tested_tree`,
`skip_when_checked_by`, `skip_when_attested`, `route_harness` with `harness_inputs`,
`skip_make_all_job` and `skip_flake_check_job`; `skip_draft_gate` now also covers
`action pins` and `flake check`. The pull request opens as a draft and `land` marks
it ready once, after the gate. The rest of the decisions, in the order they were
taken:

- **No stacking: one CI run per landed tree** — *amended below, same day.* A pull
  request whose harness a verdict skipped or routing cut leaves no `gate-tested-*`
  record, so its push runs the gate on the project's runner. Letting the recorder
  accept a verdict would leave a tree with no CI run at all, and a Mac arm64
  attestation is not CI's amd64 run. The owner chose to keep the run.
- **The draft-gate concurrency fix is folded in** (what had been its own pull
  request): the three-branch concurrency group (`-draft`, `-ready` and plain) lands
  with this change, and that pull request is closed once this one merges.
- **`pipeline`'s `meaning` is refreshed with no rev bump.** The § 9 wording
  changed, not the module, so projects are not asked again.
- **`skip_tested_tree` stays in the seed, in shadow.** (Amended: the seed no longer carries it, `release_tags` being refused beside it.) This repository's own
  `project.json` is copied into every project, so the switch is on in each new
  one, and `SKELETON_SKIP_TESTED_TREE` empty means it decides and skips nothing,
  and the nightly idles. `skip_make_all_job` and `skip_flake_check_job` stay out
  of the seed: on, they would leave a new project's `make all` or flake check off
  forever.
- **`always()`, never `!cancelled()`, on every job that needs `decide`.** A
  cancelled `decide` must not leave a required job skipped, which reads as green;
  `workflows.test.sh` refuses `!cancelled()` and a missing `always()`.
- **The verdict classifies with the event's base commit** (`base.sha` as
  `VERDICT_BASE_SHA`, and the checkout of its scripts), never the moving default
  branch (condition 4b, amended below, also requires the event base to equal the live tip): a merge between the event and the checkout would make a verdict about a
  base the pull request was not tested against.
- **The attester's right to write is `.permission`**, `admin` or `write`, never
  `role_name`: a custom role can carry any name.
- **The veto rule.** With both sources set, `gate-verdict` reads both, and each
  answers green, absent (no matching record at all) or red (a matching record that
  is not green). One red makes the verdict `gated=false` even if the other is
  green; only an absent source falls through; two absent are refused.
- **Both sources are experimental.** They rest on API behaviour read from
  documentation, so each acceptance and refusal waits for a downstream canary on
  real GitHub.
- **The recorder records only after a green gate.** The `tested tree` job needs
  `make all` (and every leg) to have succeeded, so a "Re-run failed jobs" after a
  red `make all` cannot leave this attempt's `-a1` beside the first attempt's `-a0`.

## Amended: a proof may stand for the CI run

Measured on a project that already relied on its merge app's gate and on local
attestations, the rule above left the saving almost untouched: the pull request
skipped its harness behind a proof, nothing was recorded, so the push ran the
harness again, and the two proofs cancelled out (about 19 dollars a month
recoverable out of about 460). The owner reversed the choice above for the app's
proof only, so a tree an app's check proved may land on the default branch without
a CI run of the harness:

- **What changed.** The recorder also records a head `gate decision` gated by the
  app (`gated` exactly `true`, `source` exactly `app`, the harness skipped,
  `action pins` green), as `gate-tested-<tree>-a0-app`, the source read from
  `decide`'s outputs and checked against `ci|app`. `tested-tree` accepts that name.
  Refused: a source `attest` or `none`, a red harness, a `decide` that failed, was
  skipped or was cancelled, a draft, another tree, an unknown suffix, an `-attest`
  record.
- **What it costs.** The earlier safety net, "every landed tree ran the harness in
  CI once", is gone for those trees. What remains: the nightly run once
  `SKELETON_SKIP_TESTED_TREE` is `true`, the shadow reads before that, the vetoes
  (a red check or a red attestation, a head behind its base, a change touching a
  harness input is never gated), and the exact-tree match (a default branch that
  moved before the merge changes the tree and runs everything).
- **What guards the app source.** `maestro-config-check` refuses
  `gate.skip_when_checked_by` unless the Maestro gate runs exactly `make all`
  without a `gate.env` that narrows it (`docs/agent-loop.md` § Skipping CI on what
  Maestro's gate already passed), since the app's check is now the only run of the
  guard suites before the default branch. Its residuals are named there.
- **A local attestation is not recorded.** The first version of this change
  recorded both sources (PR #214); Codex's review raised that a Mac arm64 run would
  then stand for CI's amd64 one, and this follow-up narrows it to `app`.
  A tree only an attestation proved keeps its CI harness run on the push, so the
  attestation still saves the pull request's own run and nothing more.

## Amended 2026-10-28: a cut harness leaves a `-route` record

Found by reading one pull request's runs on a project with `route_harness` and
`skip_tested_tree` both on: the router cut the pull request to scope `none`, the
`harness` job ran only the router (about 6 seconds), `harness.outputs.full` stayed
empty, so the recorder was skipped, and the push of that very tree ran `make all`
in full (about 7 minutes) although the pull request's own `make all` had just
proved that exact tree. Until then a harness cut by `route_harness` left no
record at all (the rule of `docs/project-json.md` § Skipping a tree already tested on
main), which was safe but paid the most expensive job twice
for every docs-only or no-input change.

- **What changed.** The `harness` job exposes the router's `scope` as an output
  (only with `route_harness`, `skip_tested_tree` and the `make all` job on; no byte changes otherwise). The recorder also fires
  when the harness succeeded, `scope` is exactly `none` or `docs`, `action pins` and
  `make all` (every leg) succeeded and, beside a proof switch, `decide` succeeded and
  said `gated` exactly `false`. It writes `gate-tested-<tree>-a1-route`; `a0` is
  never written with `-route` (the condition is not rendered with
  `skip_make_all_job`, and the script refuses it). `tested-tree` accepts
  `-(ci|app|route)`; `-attest` stays refused.
- **What it skips: `make all` alone.** A `-a1-route` record sets
  `skip_make_all=true` and never `skip=true`. The harness proved nothing on that
  pull request (the router chose not to run it), so the push still runs the harness
  and `action pins`, where the router decides again in seconds. The record is a
  proof of `make all` only, and a `-a0-route` record skips nothing.
- **Why it is not trusting a harness that never ran.** The only claim recorded is
  the one that was measured: `make all` green on this tree, on CI's runner. The
  scope is read from the harness job's output, never from the pull request, compared
  to exactly `none` or `docs` (empty or junk records nothing), and C1 to C5 are
  unchanged, so one live artifact still decides.
- **What it costs.** A tree that lands after a cut harness has its harness
  (router only) and pins run on the push rather than skipped: seconds, where the
  skip of `make all` is the saving.

## Amended 2026-10-28: the base must be the live tip

Found live on a project: the base branch had moved 22 minutes before the pull
request was marked ready, the head was not a descendant of the new tip, yet
`gate-verdict` printed `gated by app` and a tree record was written for the
head's tree. Cause: `github.event.pull_request.base.sha` on a `ready_for_review`
event is the base as of the last sync, and the test merge commit can be stale
too, so condition 5 (first parent equals the event's base) and the compare's
`behind_by 0` both agreed with a stale base. The proof never saw head plus the
current base, and the backend tests were skipped behind it.

Condition 4b now reads the base branch's current tip (`git/ref/heads/<base>`)
and refuses unless it equals `VERDICT_BASE_SHA`; an unreadable answer is a
refusal. It sits before the sources, so the app and the attestation are both
covered, and the workflows are unchanged (the check is in the script). Cost: a
pull request whose base moved between its last sync and ready runs the full
gate, which is correct.

## Why this shape

- **A proof is read, never claimed.** Every skip is an output of exactly `true`
  read from a script that treats any doubt as the full run, behind `always()`.
- **Required names do not change.** A skipped job passes a required check, so the
  jobs keep their names and are skipped rather than removed; only `flake check`,
  never required, is omitted.
- **The classifier is one derivation** for the router and the verdict, so the two
  cannot disagree on what a harness input is.

## What it costs

- **The tested-tree provenance.** The artifact's run is selected by head SHA and
  workflow path, and a user with write access can open a second pull request with
  the same head into a base branch they control, have that run upload a forged
  `gate-tested-<tree>-a1`, and let the push of the real merge skip. GitHub lists
  only open pull requests in a run's `pull_requests`, so the run cannot be bound
  to the merged one after the merge (a binding through that field refused every
  honest push). Accepted at the write-access level the attestation has, and
  shadow by default; a binding that survives the merge is future work.
- **The script this was ported from has the same exposure**, and the gap this
  port closed: an old green run wins over a newer red one there, where
  `tested-tree` judges the newest run.
- **`gate-attest` sees the index's view of the tree**, not ignored files, symlink
  targets outside the repository, case-only renames on a case-insensitive
  filesystem, `core.fileMode=false`, clean filters or environment variables
  (`COVERAGE_MIN=0 make all`, a `?=` knob, `PYTEST_ADDOPTS`). Only a command-line
  variable, `-i` and a command-line or `-e` `PARALLEL` are detected.
- **`always()` runs the heavy jobs of a superseded run** whose `decide` was still
  running, and what a job with every step skipped concludes in a cancelled run is
  not verified: it joins the canary list, with whether GitHub disables a public
  repository's scheduled workflows, `gate.yml` included, after 60 days of
  inactivity.
- **The push half runs the pushed commit's own `tested-tree`**, so C2 refuses a
  commit that changes the mechanism, judged by that same commit; the pull request
  half reads the base commit's scripts, and a hostile pull request's own `gate.yml`
  is review's job.
- **The rendered header comment is stale by design**: static template text that
  still says pull requests and pushes only, and two switches, kept so that a
  project that sets none keeps its bytes.
- **In this repository every added path is a harness input** (`sync.test.sh` adds
  an untracked file no manifest entry covers, `protected-branches.test.sh` reads
  any `**/.githooks/pre-commit.local`): harmless while it keeps `route_harness`
  and `skip_when_*` off, and a retired owned doc would route its re-add `docs`.
- **`close-done-issues.yml`'s prefilter is a superset by an ASCII proof**: Python's
  `IGNORECASE` also equates `ı` and the long `ſ`, which GitHub's `contains()` may
  not, and the effect is the safe one, an issue left open.
- **`gate decision` bills about a minute a run it executes**, net negative on a
  repository with little traffic, and while the skip is in shadow a new project
  pays about two billed minutes per merge.
- **`skip_tested_tree` and `skip_make_all_job` together record `-a0`**: the `make
  all` job is skipped by design, so the recorder waits for no result of it
  (neither in `needs` nor in `if`) and its `RAN` is the literal `'0'`; the push
  skips the harness and the pins, never a `make all` that no pull request ran.
