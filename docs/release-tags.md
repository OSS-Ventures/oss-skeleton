# Release tags

The opt-in module `release-tags`, rev 1, off by default. The rules live in `.skeleton/render_tags.py` (the kinds and the block), the rendered `gate.yml` and the header of `.github/scripts/ci-tag`. This doc summarises them, and where it and the code differ, the code wins.

## The model

- A pull request runs what the project's gate switches say; this module changes nothing there, except under `skip_pull_requests`, where `gate.yml` runs on no pull request at all (§ Tags only, with a merge lock). With `skip_draft_gate`, `make all` runs when a draft is marked ready. What is light on a pull request is the project's `PARALLEL` (`docs/project-json.md` § Cheaper pull request runs). Heavy suites that need services live in the project's own workflow, on tags only.
- With `skip_default_branch_push`, a push of `main` runs nothing in `gate.yml`.
- With `skip_pull_requests` as well, a pull request runs nothing in `gate.yml` either, and a merge waits for a commit status instead (§ Tags only, with a merge lock).
- A tag of an accepted kind is pushed by hand on a commit of `main`, on the human's explicit instruction for that tag, and is never moved or deleted.
- That tag's own run of `gate.yml` reruns every job, and the project's workflow runs its tag jobs on the same tag. Nothing from a pull request's run, from `main`'s run or from another tag's run counts.
- When both are green, `ci-tag green` answers yes and that environment's deploy starts. A red tag is fixed forward on `main` with a new tag.
- There is no nightly run, no automatic tag, and no alert beyond GitHub's notification.

## The three tag kinds

| Kind | Exact name | Example | Push filter |
| ---- | ---------- | ------- | ----------- |
| `staging` | `staging-[0-9]{8}-[1-9][0-9]*` | `staging-20261118-1` | `staging-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[1-9]*` |
| `preprod` | `v(0\|[1-9][0-9]*)\.(0\|[1-9][0-9]*)\.(0\|[1-9][0-9]*)-rc[1-9][0-9]*` | `v0.2.0-rc1` | `v[0-9]+.[0-9]+.[0-9]+-rc[1-9]*` |
| `production` | the same without `-rc…` | `v0.1.0` | `v[0-9]+.[0-9]+.[0-9]+` |

- `KINDS` is the one table.
- The filters are GitHub globs and broader than the rules: `staging-20261118-1x` and `v01.2.3` start a run. `ci-tag` classifies by the exact rule, so such a run ends red at `tag verdict` and `green` never accepts it.
- A staging date is checked for its shape only.
- `bash .github/scripts/ci-tag kind <name>` prints the kind.

## The `release_tags` block

The block is declared in `.skeleton/project.json`, with seven keys and their bounds as in the `docs/project-json.md` § `project.json`, field by field rows: `workflow`, `kinds`, `required_jobs`, `skip_default_branch_push`, `skip_pull_requests`, `on_demand_packages_token` (§ Private packages in the on-demand run) and `skip_on_demand_flake_check` (§ No flake check in the on-demand run). `skip_pull_requests` needs `skip_default_branch_push: true` and is refused beside the gate keys listed in the `release_tags.skip_pull_requests` row of `docs/project-json.md` (`TAGS_ONLY_REFUSED` in `.skeleton/render_tags.py` is the one list), each named with its reason; with `true`, `gate.yml` runs on a release tag alone and renders no flake check (§ Tags only, with a merge lock). **Set it only by the steps of that section**: set earlier, the sync that brings the mode drops the pull request runs while the repository still requires `make all`, `make harness` and `action pins`, and every pull request stays pending. The block is refused beside `gate.skip_make_all_job` and beside `gate.skip_tested_tree`, because the module has no nightly run. It is validated whatever the module's answer.

`python3 -I .skeleton/render_tags.py --declaration .skeleton/project.json` prints the declaration as one JSON line. It exits 0 for a valid block, 1 when the block is absent and 2 when it is invalid or unreadable.

Example (a), a project's own workflow, staging only, push of `main` dropped:

```json
"gate": {"cancel_superseded_pr_runs": true, "skip_draft_gate": true},
"release_tags": {"workflow": ".github/workflows/ci.yml", "kinds": ["staging"],
                 "required_jobs": ["coverage", "integration (rest)", "engine"],
                 "skip_default_branch_push": true, "skip_pull_requests": false}
```

Its `--declaration` line, whose `checks` ends with the gate's own verdict:

```json
{"workflow": ".github/workflows/ci.yml", "kinds": ["staging"], "required_jobs": ["coverage", "integration (rest)", "engine"], "skip_default_branch_push": true, "skip_pull_requests": false, "checks": [[".github/workflows/ci.yml", ["coverage", "integration (rest)", "engine"]], [".github/workflows/gate.yml", ["tag verdict"]]]}
```

Example (b), everything in `gate.yml`:

```json
{"workflow": ".github/workflows/gate.yml", "kinds": ["production"], "required_jobs": ["tag verdict"]}
```

The rendered `gate.yml` for example (a)'s shape (the `release-tags-push-off` fixture config) holds this `on:` block and this job:

```yaml
on:
  pull_request:
    types: [opened, synchronize, reopened, ready_for_review]
  # release_tags (.skeleton/project.json, docs/release-tags.md): a tag of an accepted kind, pushed by
  # hand on a commit of main, runs every job of this workflow once more; `tag verdict` is its verdict.
  push:
    # release_tags.skip_default_branch_push: no run on a push of main.
    tags:
      - 'staging-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[1-9]*'

  tag-verdict:
    name: tag verdict
    needs: [harness, gate, action-pins]
    if: ${{ always() && github.ref_type == 'tag' }}
    runs-on: ubuntu-latest
    timeout-minutes: 10
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          fetch-depth: 0
          persist-credentials: false
      - run: bash .github/scripts/ci-tag verdict
        env:
          TAG_HARNESS: ${{ needs.harness.result }}
          TAG_MAKE_ALL: ${{ needs.gate.result }}
          TAG_PINS: ${{ needs.action-pins.result }}
```

### Job names in `required_jobs`

- A name is what GitHub's jobs API reports for the declared workflow's run, the name `ci-tag` reads. That is the job's `name:` as GitHub expands it, or the job's id when it has no `name:`. It is never the YAML key of a job that has a `name:`.
- A matrix leg whose `name:` uses no matrix value is reported as `<name> (<the leg's values, comma-separated>)`, e.g. `shard (rest)`. A leg whose `name:` uses one is reported with its expanded name, like gate.yml's `gate-shard (<shard>)`.
- Read the names off a real run, never guess them: `gh run list --workflow <file> --limit 1 --json databaseId --jq '.[0].databaseId'`, then `gh api --paginate repos/<owner>/<repo>/actions/runs/<run id>/jobs --jq '.jobs[].name'`.
- A name that no job of the tag's run carries makes every tag red (fail closed).

## What a tag runs

The jobs of `gate.yml` and their names as it reports them on a tag:

- `make harness` runs the whole harness: a tag routes `full`, whatever `before` is.
- `make all` runs, or the legs `gate-shard (<shard>)` and their aggregator `make all` run. On a tag an unfilled gate fails them instead of skipping.
- `flake check` is rendered unless `gate.skip_flake_check_job` or `skip_pull_requests` (the mode renders none), and is skipped on a tag.
- `action pins` runs.
- `tag verdict` runs last, whatever the other three concluded, and runs `ci-tag verdict`. It is one checkout and one script, so with `gate.small_runs_on` it runs on that runner (under its own 10-minute timeout), and on `runs_on` otherwise.
  - Unproven on `ubuntu-slim`: `make -s gate-ready` (it may run project-defined targets through the project's own Makefile, needing tools the slim image may lack), the availability of `jq` and `gh`, and the unprivileged container without Docker. The proof is one real tag run in a project that sets `gate.small_runs_on`.
- `gate decision` is rendered only with `gate.skip_when_checked_by` or `gate.skip_when_attested`, and is skipped on a tag.
- `tested tree` is never rendered, since it needs `gate.skip_tested_tree`.

For the `release-tags` fixture config the render holds exactly `make harness`, `make all`, `flake check`, `action pins` and `tag verdict`, in that order.

- No switch skips a job on a tag (`skip_draft_gate`, `skip_paths`, `skip_when_checked_by` and `skip_when_attested` act on pull requests only).
- Tag runs are never cancelled. Without `cancel_superseded_pr_runs` there is no concurrency; with it, a push's group is `run-<run id>`.
- The project's own workflow puts its tag-only jobs under `push: tags:` with the same filters, copied from the rendered `gate.yml`, and triggers on those filters only (or a branch ruleset forbids tag-shaped branch names). Optionally its first step is `bash .github/scripts/ci-tag verify`, with `fetch-depth: 0`. Its pull-request-only jobs, such as a flake guard, stay as they are and stay its required checks, except in the tags-only mode, where the project strips them and takes them off the required list (§ Tags only, with a merge lock).
- Required checks do not change, except in the tags-only mode, which takes the checks of `gate.yml` off the required list (§ Tags only, with a merge lock). `tag verdict` is never a required check: it is skipped on a pull request, which a required check reads as passing.
- The project updates `AGENTS.md` § Project's "What CI gates" field. A template line: pull requests as the gate switches say plus the project's pull-request jobs; a push of `main`, nothing; a tag of an accepted kind, every `gate.yml` job ending in `tag verdict` plus the project's tag jobs; a deploy waits for `ci-tag green`.

## The cache on a tag, and warming it

- In the tags-only mode the project's own tag and deploy workflows restore no cache (§ Tags only, with a merge lock, prerequisite 7) and `gate.cache` is refused, so the warming below does not apply there.
- A tag's run restores like any run, from its own scope (empty) and the default branch's.
- It never saves. The save's `if` is the job's condition `&& github.event_name == 'push' && github.ref_type == 'branch'`, so an entry saved on a tag would sit in that tag's scope, which no pull request and no other tag reads.
- With `skip_default_branch_push`, `gate.yml` saves nothing at all. The module adds no scheduled save: a project that sets `gate.cache` and drops the push of `main` warms the cache itself, in its own workflow on the default branch. This extends `docs/project-json.md` § Restoring a toolchain cache in the gate.
- If nothing warms it, every restore misses (`Cache not found for input keys`) and the job installs cold. That is slower but never wrong: there is no `fail-on-cache-miss`.

A warm save must match what the gate restores:

- the action pin: `actions/cache/save` at `55cc8345863c7cc4c66a329aec7e433d2d1c52a9 # v6.1.0` (`CACHE_ACTION_SHA` in `.skeleton/render_cache.py`; v5 and later run on node24 and need a runner at 2.327.1 or newer);
- the key `<prefix>-<unique>`, where the gate saves `<prefix>-${{ github.run_id }}` (`RUN_KEY_SUFFIX`) and restores `restore-keys: "<prefix>-"`;
- the prefix: literals kept, `{os}` as `${{ runner.os }}` (`Linux` on every `runs_on` label), `{shard}` as the leg's shard name (one save per shard), `{hash:<glob>}` as `hashFiles('<glob>')` over the checked-out tree before any install step, because the gate's restore computes it right after readiness (`SAVED_KEY_EXPRESSION`);
- the same `path:` lines in the same order (`_cache_step`), on the same OS. GitHub restores only an entry of the same cache version, which `actions/cache` derives from the paths and the compression method (unverified here).

Only `main`'s code warms it (a push of `main` or a `schedule`, never a pull request), since a cache is as trusted as the run that wrote it. An entry unused for 7 days is evicted.

Example, generic, for `{"name": "go", "paths": ["~/go/pkg/mod", "~/.cache/go-build"], "key": "go-{os}-{shard}.{hash:**/go.sum}"}` with shards `api` and `web`:

```yaml
name: warm cache
on:
  schedule:
    - cron: '41 3 * * *'
permissions:
  contents: read
jobs:
  warm:
    if: ${{ github.ref == 'refs/heads/main' }}
    runs-on: ubuntu-latest
    strategy:
      matrix:
        shard: [api, web]
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      - id: key
        env:
          KEY: go-${{ runner.os }}-${{ matrix.shard }}.${{ hashFiles('**/go.sum') }}-${{ github.run_id }}
        run: echo "key=$KEY" >> "$GITHUB_OUTPUT"
      - run: go mod download   # the project's own install, as its gate's toolchain runs it
      - uses: actions/cache/save@55cc8345863c7cc4c66a329aec7e433d2d1c52a9 # v6.1.0
        with:
          key: ${{ steps.key.outputs.key }}
          path: |
            ~/go/pkg/mod
            ~/.cache/go-build
```

## `ci-tag`

`.github/scripts/ci-tag`, one subcommand per row:

| Subcommand | Who runs it | What it answers |
| ---------- | ----------- | --------------- |
| `kind <name>` | anyone, no repository needed | the kind whose exact rule matches the whole name |
| `verify` | a tag's workflow, first | checks that the push created the tag (not a delete or a forced move), that `GITHUB_REF` is `refs/tags/<name>`, that the kind is declared in the work tree's declaration, that the tag peels to `GITHUB_SHA` and to `HEAD`, and that the commit is on the first-parent chain of `refs/remotes/origin/main` as fetched. It appends `kind=<kind>` to `$GITHUB_OUTPUT` |
| `verdict` | `tag verdict` | runs `verify`'s checks, requires a filled gate, and requires each of the three jobs at `success`. It writes one summary line |
| `green <kind> <sha>` | a deploy | `main`'s declaration accepts the kind; a live tag of that kind peels to `<sha>`, which is on main's first-parent chain; and that tag's own runs are green. For each `checks` entry there must be the `push` run of that workflow whose `head_branch` is that tag and whose `head_sha` is `<sha>`, completed `success` at its latest attempt, with each listed job at `success`. Several tags of the kind on one commit are judged one by one, and one green tag is enough. A green run of another tag never counts. It prints nothing |
| `newest <kind>` | a deploy's reconciliation | among the 20 tags of the kind nearest main's tip on its first-parent chain, the nearest one `green` accepts. It prints the commit on stdout and the tag name on stderr. `newest` has two non-yes answers, as `forward` does: exit 1: no green tag among the nearest 20 (nothing to deploy), no release_tags block on origin/main (the module turned off), a kind origin/main's declaration does not accept, or a usage error; exit 2, nothing on stdout: a nearer tag or the means of listing the tags could not be read (a failed call, an invalid or unreadable declaration on origin/main, origin/main moved since the checkout fetched it: a retry clears it); a deploy must fail, not skip |
| `forward <sha> <serving\|none>` | a deploy, before it deploys | whether `<sha>` is the commit in service or nearer main's tip than it, on origin/main's first-parent chain. `none` (nothing in service) passes with a note. Exit 1: `<sha>` is strictly older, or a usage error. Exit 2: cannot tell (a malformed id, an annotated tag's object id, no `origin/main`, a shallow history, a commit absent from the clone or off the chain). It makes no call and needs no token; it prints nothing |

Exit 0 means yes; 1 means no or any failure, a usage error included; the cause goes to stderr. `forward` and `newest` have two non-yes answers (for `forward`, 1 is older, 2 is cannot tell); `newest`: exit 1: no green tag among the nearest 20 (nothing to deploy), no release_tags block on origin/main (the module turned off), a kind origin/main's declaration does not accept, or a usage error; exit 2, nothing on stdout: a nearer tag or the means of listing the tags could not be read (a failed call, an invalid or unreadable declaration on origin/main, origin/main moved since the checkout fetched it: a retry clears it); a deploy must fail, not skip.

- Producer modes read the work tree's declaration. Consumer modes read `refs/remotes/origin/main`'s copy, so any checkout that runs `verify` or `green` needs `fetch-depth: 0`. A stale ref answers as of its fetch.
- Membership is ordinary git ancestry when the check runs. It proves the commit is on main now, not that it was when the tag was pushed.
- The endpoints are `repos/<repo>/tags` (every page read first; a failed page refuses), the workflow's runs, `actions/runs/<id>/jobs?filter=latest` (every page), `repos/<repo>/git/ref/heads/main` and `repos/<repo>/git/matching-refs/heads/<tag>`. A job carried over from an earlier attempt counts only for the run's latest attempt; this is unproven.
- Outside Actions, the repository comes from the `origin` remote (github.com only) and the token from `gh`'s login. The variables that reroute `gh` and `git` are unset first (the list is in the script's first lines).
- It needs bash 3.2, git, jq, gh and python3.
- Its suite is `bash .github/scripts/ci-tag.test.sh`, run by oss-skeleton's own `make harness`; a `*.test.sh` is skeleton-only, so a project does not receive it (`.skeleton/manifest`).
- The script's header owns these rules; where this table differs from it, the table is the bug.

## A deploy that waits for a green tag

This is the project's own workflow; the skeleton ships none.

- It triggers on `workflow_run` of both workflows (`workflows: [gate, <project workflow name>]`, `types: [completed]`), and only when `github.event.workflow_run.event == 'push'` and the run's `conclusion == 'success'`. When `workflow` is gate.yml it listens to `gate` alone.
- `head_branch` goes through env and must classify as the environment's kind (`ci-tag kind`). Then `ci-tag green <kind> "$SHA"` runs, with `SHA` from `github.event.workflow_run.head_sha` through env and `GH_TOKEN: ${{ github.token }}`. Exit 0 deploys. Exit 1 means the other run of that tag is pending or red, or a call failed: do nothing, because the next completion re-checks.
- Check out main with `fetch-depth: 0` and `persist-credentials: false`; the checkout is a full clone, with no `filter`: `forward` refuses a partial clone (exit 2, "a partial clone cannot be read offline") because git could fetch a missing commit from the promisor remote instead of answering from the checkout. Permissions are `contents: read` and `actions: read`.
- The commit is the identity: the sketch hands over `sha`, never `head_branch`, and a second tag on an already green commit redeploys that same commit whatever its own runs say. A deploy keyed on the tag name is not covered by `green`. A repeat must be idempotent: two completions can both see both runs green.
- Concurrency `deploy-<env>` with `cancel-in-progress: false` (`.claude/rules/skeleton-github.md` § Deploy workflows). One deploy runs, the newest waits, and GitHub drops pending runs in between; that serialises deploys but never orders them by tag age, so the `workflow_run` path also deploys only when its `SHA` equals `ci-tag newest <kind>`: an older tag turned green late (a re-run job) must not roll the environment back. A project that needs every tag runs its own queue. In the sketch `newest` has three answers: exit 0 with the commit; exit 1: no green tag among the nearest 20 (nothing to deploy), no release_tags block on origin/main (the module turned off), a kind origin/main's declaration does not accept, or a usage error (`go=false`, the step ends green); exit 2, nothing on stdout: a nearer tag or the means of listing the tags could not be read (a failed call, an invalid or unreadable declaration on origin/main, origin/main moved since the checkout fetched it: a retry clears it); a deploy must fail, not skip. On 2 the step fails (`exit 1`) so the run is red and visible and nothing deploys; an older tag is never returned then. What 2 covers: a failed API call, an incomplete or malformed answer, a branch with a tag's name, ambiguous runs, a re-run in progress, a shallow checkout, an unreadable main, an invalid or unreadable declaration on origin/main, origin/main moved since the checkout fetched it (a retry clears it), a token that cannot list tags. The next completion or the scheduled reconciliation retries, which clears a transient failure. A tag read and found not green, or on its first attempt still running, is skipped as before. A re-run in progress of a nearer tag (its `run_attempt` above 1, not completed) pauses `newest` for that kind until it ends, because an earlier attempt may have been green and deployed. Residual: `newest` protects against a nearer tag that could not be read. A nearer tag whose latest attempt was read and ended red or cancelled is skipped, so if that tag had been green and deployed before someone re-ran its workflow, `newest` returns the older green tag and the scheduled reconciliation would deploy it; `ci-tag forward` refuses that when the project reads its commit in service (below) from every serving replica (a reader that samples one replica of a mixed fleet can still pass a rollback), and without a reader the residual stands; the same holds when one of several required workflows of the tag ends red while another is still being re-run. Rule for the human: never re-run the workflow of a tag that is deployed; set the pause variable first, or push a new tag fixed forward. A tag made permanently ambiguous (a branch run sharing its name and commit stays in the runs listing for the retention period) blocks `newest` for that kind while it is the nearest candidate before the first green one, and a retry does not clear it: the human pushes a new tag, fixed forward on main, or deletes the stray run.
- Any dispatch path that is not a deliberate human rollback (a manual or scripted dispatch, the schedule) also keeps "not behind what is serving", and `ci-tag forward "$SHA" "$SERVING"` is what keeps it: `sha` equal to `ci-tag newest <kind>` is no substitute, because `newest` only orders the tags among themselves and returns the older green tag in exactly the residual case above. Without a reader of the commit in service, that residual applies to the scheduled and manual runs too. When the residual case happens with a reader, the scheduled reconciliation goes red on every run until a human acts, and that red is the signal, not noise to silence. The same path honours the project's pause switch, the repository variable `DEPLOY_PAUSED_STAGING` in the sketch (set means no deploy). A project that defers a tag by hand must set it, or the scheduled reconciliation deploys that tag at its next run. `green` alone answers "verified", never "should be deployed now": a long-running release dispatching for an older tag after a newer one deployed would roll the environment back.
- Known cost: the sketch triggers on `workflow_run` of both workflows with no branch filter, so every pull-request completion of either workflow starts a deploy run whose job is skipped by its `if`. Under a queueing concurrency group one pending run is kept and the others are dropped, so a skipped run can take the pending slot and evict a real pending deploy (A is deploying, B's runs complete and B is pending, a pull request's `ci` completes and its skipped run replaces B's). B then waits for the next scheduled reconciliation, which is what recovers it: with the unfiltered trigger, that reconciliation is not optional. A `branches:` filter on the tag patterns is a remedy a project may adopt: a downstream first tag showed a tag-push run's `head_branch` is the tag name, but no run with that filter in place has been observed (§ Proven and not yet). Whether job-level concurrency avoids the eviction is unverified.
- An optional scheduled reconciliation (hourly or other) runs `ci-tag newest <kind>`, then `green` on its output, for a deploy deferred by hand (for example until a migration is applied).
- A rollback goes only to a sha for which `green <kind> <sha>` exits 0, and past `forward` only by the override below.
- **What the project supplies: a reader of the commit in service.** One command that prints the full commit id of what is running, or `none`, and exits non-zero when it cannot tell. It reads what is live: the running image's OCI label `org.opencontainers.image.revision`, or a version endpoint or environment variable that the serving instance reports and the build stamped. Rules: account for every replica that serves traffic, not one of them: during a rolling or partly failed deploy A and B can both serve, and a request that lands on A would let `forward A A` pass a rollback of B. The reader verifies that every serving replica reports one revision and prints it; when replicas disagree, or any cannot be determined, it exits non-zero so the deploy fails closed. Print the bare id, no leading space, no trailing whitespace and no carriage return (a CRLF endpoint or a padded value makes `forward` exit 2 with only "not a full 40-character id"); `none` only on positive evidence (the service does not exist yet), never for an empty answer, an error or a timeout; read what runs, not what was attempted (a half-failed deploy left the old commit in service); print the peeled commit, not an annotated tag's object id; not GitHub's automatic environment deployment, whose sha is the run's own `GITHUB_SHA` (GitHub's documentation, not observed here), which for `workflow_run` and `schedule` is main's tip, not the deployed `SHA`. A reader that can only read a record (a file in a bucket, a GitHub Deployment the deploy step creates with `sha` set to the deployed commit) must check the record against the live revision and fail when they differ. A record written after the deploy succeeds is a weaker source, with a residual: a run interrupted between switching traffic and writing the record leaves the record on the old commit A while B serves, the next run reads A, and `forward A A` passes a rollback from B to A. With no reader, delete the `forward` lines of the sketch: today's behaviour, and the residual above stands with its rule.
- **Going backwards on purpose.** Preferred: fix forward, a revert on main and a new tag; `forward` passes because the revert is newer. When that cannot wait, or when `forward` cannot place the commit in service (a rewritten main, a broken reader), the override lives in the project's deploy workflow, never in `ci-tag` and never as a standing variable (a flag left set would turn every later scheduled run into an unrefused rollback): a `workflow_dispatch` input `override_sha`, passed through env and checked against a full 40-character id, never interpolated into `run:`. It still requires `ci-tag green <kind> "$override_sha"`, still runs `forward` and prints its answer as `::warning::` plus a step-summary line naming the actor, the commit in service and the target, and ignores the pause switch for that human act while `schedule` and `workflow_run` keep honouring it. The human sets the pause first, or the next scheduled reconciliation sees `newest` ahead of the rolled-back commit and deploys forward again.

Sketch, generic names:

```yaml
name: deploy staging
on:
  workflow_run:
    workflows: [gate, ci]
    types: [completed]
  schedule:
    - cron: '17 * * * *'
permissions:
  contents: read
  actions: read
concurrency:
  group: deploy-staging
  cancel-in-progress: false
jobs:
  deploy:
    if: ${{ github.event_name == 'schedule' || (github.event.workflow_run.event == 'push' && github.event.workflow_run.conclusion == 'success') }}
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          ref: main
          fetch-depth: 0
          persist-credentials: false
      - id: pick
        env:
          GH_TOKEN: ${{ github.token }}
          EVENT: ${{ github.event_name }}
          PAUSED: ${{ vars.DEPLOY_PAUSED_STAGING }}
          TAG: ${{ github.event.workflow_run.head_branch }}
          SHA: ${{ github.event.workflow_run.head_sha }}
        run: |
          set -uo pipefail
          if [ -n "$PAUSED" ]; then echo "go=false" >> "$GITHUB_OUTPUT"; exit 0; fi
          if [ "$EVENT" != schedule ] && [ "$(bash .github/scripts/ci-tag kind "$TAG")" != staging ]; then
            echo "go=false" >> "$GITHUB_OUTPUT"; exit 0
          fi
          RC=0; NEWEST=$(bash .github/scripts/ci-tag newest staging) || RC=$?
          if [ "$RC" -eq 2 ]; then echo "a newer staging tag could not be read: deploying nothing" >&2; exit 1; fi
          if [ "$RC" -ne 0 ]; then echo "go=false" >> "$GITHUB_OUTPUT"; exit 0; fi
          if [ "$EVENT" = schedule ]; then
            SHA=$NEWEST
          elif [ "$NEWEST" != "$SHA" ]; then
            echo "go=false" >> "$GITHUB_OUTPUT"; exit 0
          fi
          # The project's reader of the commit in service (a project without one deletes these lines).
          SERVING=$(the project reader of the commit in service) || { echo "cannot read the commit in service: deploying nothing" >&2; exit 1; }
          RC=0; bash .github/scripts/ci-tag forward "$SHA" "$SERVING" || RC=$?
          if [ "$RC" -eq 1 ]; then echo "$SHA is older than $SERVING in service: deploying nothing" >&2; exit 1; fi
          if [ "$RC" -ne 0 ]; then echo "cannot tell whether $SHA is behind what is in service: deploying nothing" >&2; exit 1; fi
          if bash .github/scripts/ci-tag green staging "$SHA"; then
            { echo "go=true"; echo "sha=$SHA"; } >> "$GITHUB_OUTPUT"
          else
            echo "go=false" >> "$GITHUB_OUTPUT"
          fi
      - if: steps.pick.outputs.go == 'true'
        env:
          SHA: ${{ steps.pick.outputs.sha }}
        run: echo "the project's own idempotent deploy of $SHA"
```

## The tag rulesets, before any deploy

A prerequisite: enable no deploy until both exist. Under Settings → Rules → Rulesets, create two tag rulesets targeting `refs/tags/v*` and `refs/tags/staging-*`:

- (A) restrict creations, with the Repository admin role as the only bypass;
- (B) restrict updates and deletions, and block force pushes, with no bypass.

Check: a tag push by someone who is not an admin is refused.

Why they are part of the trust boundary: a tag push runs the tagged commit's own workflow files, including a commit that is not on main. Only `ci-tag`'s first-parent check keeps such a run from counting; the rulesets decide who can start one, and stop a green tag from being moved. An agent holding an admin credential can still create a tag; only the `AGENTS.md` rule stops it. A project workflow triggers on the tag filters only, or a branch ruleset forbids tag-shaped branch names, so that no branch push can start a run that looks like a tag's.

## Adopting it in a project

A project gets the module from the first sync after the pull request that adds it is merged. That sync stops on the new `release-tags` question (rev 1, off by default), as for any module added after a project answered (`docs/sync.md` § Modules), until `/skeleton-sync` answers it.

Files a sync newly owns, whatever the answer: `.skeleton/render_tags.py` (through `owned .skeleton/`; the renderer fixtures under `.skeleton/render-fixtures/` are skeleton-only and never ship) and `docs/release-tags.md` (its own manifest line). While the module is on, it also owns `.github/scripts/ci-tag` (through `owned .github/scripts/`; an active file, withheld when off); its suite `ci-tag.test.sh` is skeleton-only and does not ship.

`gate.yml` re-renders byte for byte until a block is declared. The sync never touches anything under `scripts/`, or a hand-kept declaration file.

Steps, in order:

1. Answer on.
2. Create the rulesets.
3. Declare the block in `.skeleton/project.json` (seeded, so it is the project's), run `make skeleton-render`, and commit `gate.yml`.
4. Add the project workflow's tag triggers.
5. Read the `required_jobs` names off a run.
6. Update "What CI gates".
7. Add the warm workflow, when there is `gate.cache` and the push of main is dropped.
8. Add the deploy.
9. Push the first tag by hand on the human's instruction; it is the canary.

Lesson: a project whose release or deploy tooling hands control to the target commit's own scripts verifies the green tag with the current helper (`ci-tag green`) before handing over, because a commit older than the adoption carries the old rule.

## Tags only, with a merge lock

An option of this module: `"skip_pull_requests": true` in the `release_tags` block, valid only with `skip_default_branch_push: true`. **Set the key only by the install order below**: a key set before install step 2 makes the sync that brings the mode drop the pull request runs while the old required checks still wait.

- `gate.yml` runs on a release tag only: nothing on a pull request, nothing on a push of `main` (`.skeleton/render-fixtures/expected/release-tags-tags-only/gate-proof.yml`). The tag's run, `tag verdict` and `ci-tag green` stay the release verdict.
- GitHub refuses a merge until the commit status `skeleton/local-gate` is on the pull request's head. The lock guards against forgetting, not against cheating: anyone with write access can post it.
- **The flake check moves into the gate that earns the status.** `gate.yml` renders no `flake check` job in the mode, so `local-gate run` runs `make flake-check` first, against HEAD's merge-base with the pull request's base (`land` passes it as `SKELETON_FLAKE_BASE`; without it `origin/HEAD` when it resolves, else `origin/main`), and a red one records nothing (result `red`, so `land` posts nothing); `gate-on-demand.yml` runs it too, on the gate job (the first `gate-shard` leg), before `make all`, on a full-history checkout, and posts nothing when it fails. Under shards it runs on the first leg only, with that leg's toolchain (`base`, that shard's profile and `gate`), so `test-changed` must be runnable there, as it must be under `base` and `gate` for `gate.yml`'s flake job outside the mode; a project where no leg can run it declares `skip_on_demand_flake_check` (§ No flake check in the on-demand run). `local-gate` records a passed flake check beside `make all`'s record (`<git common dir>/skeleton-flake-check/<tree>-<base>`), and `recorded` needs both: a tree only a plain `make all` recorded runs the flake check alone. `gate-attest post` asks `local-gate check` too and refuses, in the mode, without that evidence, and whenever `check` cannot tell whether the mode is on. `land` passes the pull request's base as `SKELETON_FLAKE_BASE`. When `make flake-ready` refuses (no `test-changed`, a placeholder, the `tdd` module off) both skip with a notice, as CI's job does. Outside the mode nothing changes. The lock guards against forgetting, not cheating, so a hand-picked narrower base is not defended against.
- Every pull request needs the status, docs-only included: a required status has no exemption.
- The key is refused beside the `gate` switches that shape pull request runs only, and beside `gate.cache`; `TAGS_ONLY_REFUSED` in `.skeleton/render_tags.py` lists them with their reasons, and each refusal ends with the hand edit: `delete gate.<key>`. The seed carries `cancel_superseded_pr_runs` and `skip_draft_gate`, so a new project deletes those two before it sets `skip_pull_requests`, and nothing before it declares the block.

### Prerequisites, each checked
1. The module is on, the block declares `skip_default_branch_push: true`, both tag rulesets exist (§ The tag rulesets, before any deploy), and a tag of each declared kind passed `ci-tag green`.
2. Every `required_jobs` entry reports on a tag, read off the last tag's run (§ Job names in `required_jobs`). Check again after install step 2.
3. `make gate-ready` passes, and `PARALLEL` names `harness-linux` (`harness` counts on a Linux machine only; off Linux `harness-linux` uses Docker when it is available, and otherwise runs the project check natively when the project has no suite of its own).
4. No step sets `packages_token`, and the gate needs no secret; otherwise either the team accepts that the on-demand run refuses (§ Known limits below), or the project accepts the packages token in writing (`on_demand_packages_token`, § Private packages in the on-demand run). A gate that needs any other secret still refuses.
5. No merge queue: GitHub's is off on the default branch, and Maestro's `merge.mode` is not `queue` (`maestro-config-check` refuses it in a project's own `.maestro.yml`, where one still exists; Maestro holds the config otherwise, `docs/agent-loop.md` § The held config and deleting a project's own `.maestro.yml`). The tag's full run is what tests the merged combination.
6. Local gates at once: three per clone by default, one per worktree. Set `git config --global skeleton.localGateSlots <n>` (1 to 16, read from the global scope only) only to change that number; a value that cannot be read or is out of range is refused as `config` (header of `.github/scripts/local-gate`). The limit is per clone, so two projects open on one machine each run their own. Whatever the number, the project's gate targets must not contend across worktrees for a real resource: a fixed port, a shared database or schema, a Docker container, volume or network name, or a fixed path outside the worktree (the lot env file's offsets, `docs/lots.md` § The lot env file).
7. The project's own tag and deploy workflows restore no Actions cache (a default the human may overturn). The on-demand run executes a pull request's code in the default branch's cache scope; if that code can write the cache with no cache step (documented, not observed), a workflow that restores it on a tag or at a deploy would read what it wrote. `gate.cache` is refused for the same reason and covers `gate.yml` alone (see also § The cache on a tag, and warming it).

### Install order
1. Sync the skeleton release that carries the mode through an ordinary pull request. `gate-on-demand.yml` lands inert.
2. On a branch:
   - set the key, remove every refused `gate` key, run `make skeleton-render`, and commit `.skeleton/project.json` and `.github/workflows/gate.yml` together;
   - remove the pull request and push-of-`main` triggers from the project's own workflows;
   - fill `AGENTS.md` § Project "What CI gates": a pull request runs nothing in Actions (the local gate, flake check included, or the on-demand run); a push of `main` runs nothing; a tag of an accepted kind runs every `gate.yml` job, ending in `tag verdict`, plus the project's tag jobs; a deploy waits for `ci-tag green`.
   - the same rewrite moves two more things: the project's own workflow guards (a project test that pins a pull request trigger on one of its workflows) change with the triggers removed above, and the part of `AGENTS.md` outside the skeleton markers, which `docs-check` holds to a size limit, must still fit once "What CI gates" says the above.
3. Open it as a draft and, where the project has the `land` skill, run it (§ Ready for review); otherwise run `.github/scripts/local-gate run`, then `.github/scripts/gate-attest post <sha>`. Either runs the local gate and posts `skeleton/local-gate`.
4. A human administrator, in every ruleset and branch protection of the default branch:
   - removes `make all`, `make harness`, `action pins`, the `gate-shard (…)` legs and the project's pull request jobs from the required checks, because a required check that no run reports stays pending forever;
   - keeps "Require branches to be up to date" off;
   - keeps the bypass list to the Repository admin role, never Maestro's App or any bot: an App in the list merges with no status (documented, not observed);
   - does not require the status yet;
   - from here on, merge only pull requests that carry the status: the old checks no longer guard anything.
5. Merge it.
6. On the next pull request, someone with write access runs `gh workflow run gate-on-demand.yml --ref <default branch> -f pull_request=<n>`. The run goes green, and the status shows from `github-actions[bot]`.
7. Require `skeleton/local-gate`, with the source "any source".
8. Check:
   - the next pull request has no `gate.yml` run (`gh run list --workflow gate.yml --commit <head> --json databaseId --jq length` prints 0), and it stays blocked until the status arrives;
   - the next tag runs every job, and `ci-tag green` answers.

### Who posts the status, and the administrator bypass
- **`land`, the local gate** (where the project has the `land` skill; otherwise `.github/scripts/local-gate run`, then `.github/scripts/gate-attest post <sha>`)**:** for work on a machine that runs `make all` (Linux, or Docker when available; without Docker a project with no suite of its own runs its project check natively), by an author with write access. `local-gate` prints a code; `land` posts only after a `recorded` result for that head, once the project's own pull request workflows have shown their runs and the head is still the pull request's. The codes and the steps are `land`'s (the `land` skill, § Ready for review, where installed), and `docs/project-json.md` § Running the gate locally before ready.
- **The on-demand run, `gate-on-demand.yml`:** for a pull request of a robot other than Maestro, a head changed on GitHub's site ("Update branch", an accepted suggestion), a machine with no Docker, an author without write access (unless the project accepted the packages token: a fork's head then takes the local gate), `land`'s codes `unrecorded`, `no-docker` or `git` (a tree `gate-attest` refuses), or a Maestro pull request a human pushed to. Someone with write access starts it for one pull request. It runs the flake check (`make flake-check`, unless the project declared `skip_on_demand_flake_check`), `make harness` and `make all` on that head with no secret and no write token (the one exception: the packages token a project accepted, § Private packages in the on-demand run), posts only when the flake check (when run), `make harness` and `make all` are all green, on the exact SHA it resolved, and never posts a failure. What it checks and when it withholds: the header of `.github/scripts/gate-on-demand`.
- **Maestro, once it posts the status** (as Maestro's session reported, not verified here)**:** its publisher posts after its gate, when the head it checked is still the pull request's. Drafts with a green gate and docs-only runs carry the status. Its App needs "Commit statuses: write" (`docs/agent-loop.md` § What the project owner sets). With `maestro:go` and `maestro:merge` both given, a direct merge mode exists on Maestro's side and reaches this skeleton's contract at a later sync (as reported, not verified here); until then a human merges.
- **The administrator bypass:**
  - Maestro pull requests nobody pushed to, until Maestro posts the status;
  - after that, as Maestro's session reported: a Maestro gate excused because `main`'s own tip is red, and a stacked pull request;
  - a pull request of a secrets project that cannot run locally, or of a `packages_token` project that did not accept the token in the on-demand run, or whose pull request changes that acceptance or comes from a fork.
  - Outside Maestro's own pull requests while Maestro posts no status, it is never the routine path.

### What still runs outside `gate.yml`
- `close-done-issues.yml`, when a pull request or an issue is closed: it closes issues, on `ubuntu-slim`, and runs no test.
- `gate-on-demand.yml`, by hand only.
- The project's own workflows, until it strips them (install step 2).

The mode is not a kill switch for Actions.

### Turning it off
1. On a branch, in one pull request: remove the key, run `make skeleton-render`, restore the project's own pull-request and push-of-`main` triggers that install step 2 removed, and refill `AGENTS.md` § Project "What CI gates" for pull requests that run `gate.yml` again. Open it: its merge ref runs `gate.yml` again.
2. That pull request still needs the status, and `land` will not post it: the head's `project.json` no longer holds the key, so `local-gate` is out of the mode. Either someone with write access starts the on-demand run for it (`gh workflow run gate-on-demand.yml --ref <default branch> -f pull_request=<n>`; it reads the default branch's file, which still declares the mode), or a human administrator drops the required `skeleton/local-gate` before the merge.
3. Merge it, on the human's instruction.
4. A human administrator restores the required checks (`make all`, `make harness`, `action pins`, the `gate-shard (…)` legs and the project's pull request jobs), only once they have reported on a pull request: read the names off that pull request's runs, because a required check that no run reports stays pending forever.
5. Drop the required `skeleton/local-gate` if step 2 did not.
6. Re-enable a merge queue if wanted.

The on-demand workflow stays, inert.

### Private packages in the on-demand run
An option of the same block: `"on_demand_packages_token": true`, valid only with `skip_pull_requests: true` and with a toolchain step carrying `packages_token` (`docs/project-json.md` § Private packages for the gate). It is the project's written acceptance that the on-demand run hands its own read-only `GITHUB_TOKEN` to its `make all` job, as `gate.yml` already does. Without it the run fails closed on a `packages_token` project, as before.

- **What renders.** The `gate` job, or every `gate-shard` leg, holds `permissions: contents: read, packages: read`; the one `packages_token` step holds `env: GITHUB_PACKAGES_TOKEN: ${{ secrets.GITHUB_TOKEN }}`; the readiness step no longer refuses private packages. The `make harness`, `resolve`, `post` and aggregator jobs never change. The permission belongs to the job, so with shards every leg holds it, a leg whose profile has no `packages_token` step included: the same trade-off as `gate.yml`. `gate-on-demand-workflow.test.sh` accepts that widening and nothing near it.
- **The cost, accepted.** The whole gate job can obtain the token while it runs, the pull request's own Makefile and any pinned action included. It is read-only, `contents` and `packages`, and reads every package the repository was granted.
- **A fork's head never receives it.** With the key on, `gate-on-demand resolve` refuses a pull request whose head repository is not this one, a null one included, with a line naming the local gate. A dispatch runs in the base repository with the base's token, so GitHub's own rule for a fork's pull request does not apply: the refusal is the boundary. The grant is read from the workflow that is running, not from `project.json`: the run refuses when that workflow and `project.json` disagree on the grant (`make skeleton-render` re-renders it), and the fork refusal is decided from the workflow that is running. Any `packages` entry at a permission's place in that workflow counts as the grant, whatever its value or spelling: what the script does not recognise reads as granted, never as absent.
- **A project that reads its packages through a stored token today** first grants its repository access to each package (the package's settings, Manage Actions access); the run's own token reads only what the repository was granted. The experiment behind this design was run with a repository that published the package, not with that setting.
- **Turning the key on or off changes the rendered `gate-on-demand.yml`**, so that pull request cannot be gated on demand (the run refuses a head whose workflow differs from the default branch's) and takes the local gate or the administrator bypass. A re-run of an earlier run keeps that run's own workflow, so removing the key does not withdraw a run already started.
- **The rendered header changed for every project**, the key off included: a pull request opened before that sync must take the default branch's workflow again (update the branch) before the on-demand run accepts it.

### No flake check in the on-demand run
An option of the same block: `"skip_on_demand_flake_check": true`, a boolean, default `false`, valid only with `skip_pull_requests: true` (any other value, or the key beside `skip_pull_requests: false`, is refused with a reason). Set it when no single leg of the on-demand run can run the project's whole `test-changed` (its changed tests need services or dependencies no one leg installs), so a pull request that changes a test could never get a green on-demand run and nothing would post `skeleton/local-gate` on that path.

- **What renders.** `gate-on-demand.yml` has no step that runs tests before `make all`: the flake step becomes one step, on the same condition (the first leg alone under shards), that prints `flake check not run on demand: release_tags.skip_on_demand_flake_check (.skeleton/project.json); the local gate runs it`. The gate job's checkout keeps `fetch-depth: 0`, so a project target that reads history still works. Without the key, or with `false`, the workflow is byte-for-byte what it was.
- **The local gate is unchanged.** `local-gate run` still runs the flake check in the mode, whatever this key says; only the on-demand path is left out.
- **The cost, accepted.** A pull request gated on demand gets `skeleton/local-gate` with no flake check anywhere: the lock is weaker on that path than on the local one. A project that sets the key accepts that in writing.
- **Turning the key on or off changes the rendered `gate-on-demand.yml`**, so a pull request opened before the sync must take the default branch's workflow again (update the branch) before the on-demand run accepts it.

### What the lock does not prove
- The merge result: the status proves that the head's tree passed, not what `main` becomes with what it gained since. The tag's full run is the net, and a red tag is fixed forward.
- The action pins' remote resolution, which now happens at the tag's `action pins`.
- Honesty: anyone with write access can post the status.

### Known limits
- A gate that needs a secret cannot use the on-demand run, and neither can a gate that needs private packages without `on_demand_packages_token`. Its candidate jobs hold no secret, packages token or OIDC, so the run fails and posts nothing. Such a project keeps the local gate or the administrator bypass.
- A gate that needs a submodule's files fails in the on-demand run as it does in `gate.yml`, and posts nothing: neither workflow's checkouts initialise a submodule. A tree that merely holds a gitlink the gate does not read is gated on demand, although `gate-attest` refuses it for the local gate.
- A pull request that changes `gate-on-demand.yml` (its toolchain, runner, shards or pins) is refused by the on-demand run and needs the local gate: the dispatched file is the default branch's, so the head would otherwise be posted for a configuration it never ran under. `gate-on-demand resolve` compares the file's git blob at the default branch's commit and at the head.
- The project's own caches: prerequisite 7 is a default, documented and not observed.
- Without `skip_on_demand_flake_check`, the flake check runs on the first leg alone with that leg's toolchain: a project whose changed tests need what no one leg installs gets no green on-demand run for a pull request that changes a test. With the key, the on-demand run runs no flake check at all (§ No flake check in the on-demand run).
- With `on_demand_packages_token`, a pull request from a fork is refused by the on-demand run and takes the local gate (§ Private packages in the on-demand run).
- GitHub behaviours read from its documentation, not observed:
  - who may dispatch, and which file a dispatch runs;
  - the base token posting a status on a fork's or a robot's head;
  - "any source" accepting both a user and `github-actions[bot]`;
  - the admin role's bypass;
  - an App in a bypass list merging with no status;
  - the adoption pull request's merge ref;
  - a merge queue waiting on its own commit.
- Not observed on GitHub, for the packages token of the on-demand run (§ Private packages in the on-demand run):
  - that a repository granted a package through its Manage Actions access setting, rather than as the package's publisher, reads it on a dispatch;
  - that a robot-authored pull request's run of `gate.yml` receives `packages: read`;
  - whether the token also reads organisation packages of internal visibility that were never granted;
  - that the pulls API gives a null head repository for a deleted fork (the refusal fails closed either way).
- Maestro's direct merge mode is in this skeleton's contract (`.skeleton/maestro`); that its publisher posts the status is what Maestro's session reported, not observed from here.
- Nothing checks that the GitHub lock is set.

## Moving from a hand-built form

- The declaration moves from a separate file (such as `.github/ci-tag.json`) to `release_tags`, which adds `skip_default_branch_push`. Delete the old file once the deploy calls the new script.
- The script moves to `.github/scripts/ci-tag`, owned by the sync. `kind`, `verify` and `green` keep the same 0/1 exits and stdout, and `newest` too except that it exits 2 when a nearer tag could not be read; `verdict` is added. There is no `full`: call `green <kind> <sha>` instead. `green` prints nothing.
- The copied gate jobs go away: `gate.yml`'s tag run replaces them, and `green`/`newest` require its `tag verdict` whenever `workflow` is another file, so the deploy listens to both workflows.
- A green run of another tag on the same commit no longer counts.
- `gate.skip_tested_tree` and `gate.skip_make_all_job` stay off.
- With the push of main dropped, `gate.cache` is restore-only, so warm it.
- The local gate is not part of this module. The default branch is `main`.

## Proven and not yet

- Read from the pinned checkout's source, not observed on a run: a `fetch-depth: 0` checkout holds `refs/remotes/origin/*` and the tags.
- Documented by GitHub, not observed on a run: a tag's cache is readable only from that tag; a concurrency group keeps one pending run.
- Observed on a downstream project's first real tag (reported by that project's own session, not by a run in this repository), with one annotated tag of one kind, on one project:
  - the production filter `v[0-9]+.[0-9]+.[0-9]+` started exactly one `gate` run and one project-workflow run on that tag's push, each with `head_branch` the tag name and `head_sha` the commit, and the push of main started none under `skip_default_branch_push`. This says nothing about anchoring or about other kinds;
  - an annotated tag works: `ci-tag verify` passed in the project workflow's first job on `ubuntu-slim` with `fetch-depth: 0`, and `tag verdict` passed in `gate.yml`. Held per verify passing, not inspected one by one: `GITHUB_SHA` is the commit, the peel, the first-parent test, "created by this push", and the `created`/`deleted`/`forced` fields as such;
  - on the tag, `gate.yml` ended with action pins, `make harness` and `make all` at success, and `gate decision` skipped;
  - `github.ref_type` is `tag`: held per `tag verdict` running, whose `if` needs it;
  - the jobs API names matrix legs `name (value)`, such as `shard (rest)` and `shard (run 1/3)`, and they equaled the declared `required_jobs`;
  - held per `ci-tag green` passing on the annotated tag, not inspected one by one: `repos/<repo>/tags` returns the commit sha for an annotated tag, `git/matching-refs/heads/<tag>` answers a 200 array and not 404, and a tag-push run's `path` has no `@ref` suffix (`green` selects runs by `path`). The `path` fact was also reported directly by another downstream project's reviewer;
  - on the consumer side, the deploy workflow's `workflow_run` trigger, on the default branch, started two runs, one per workflow completion. The first, with the gate finished and the other workflow still running, ended green with nothing to do. The second passed `kind`, `newest <kind>` returned the commit and `green <kind> <sha>` passed, on `ubuntu-slim` with `actions: read` and `contents: read`, and then signed in by OIDC and ran `gcloud`, where `setup-gcloud` installs fine on `ubuntu-slim`. The project's build-and-deploy job was skipped there (nothing to build), so it has not run to completion;
  - both tag rulesets were active on that project's repository, so rulesets on its plan are observed there, and only there.
- Not observed yet:
  - that a push filter matches the whole name (anchoring), and that a tag of another kind starts no run; the broader-than-the-rules examples above (`staging-20261118-1x`, `v01.2.3`) remain unobserved;
  - the build-and-deploy job running to completion;
  - a red tag, and a second tag on the same commit;
  - `jobs?filter=latest` after a re-run of failed jobs;
  - the path of `green` and `newest` run from a workstation;
  - `::error::` lines becoming annotations;
  - `gate.cache` restored from a project's own warm save;
  - the cache version rule;
  - that `gh api --paginate` exits non-zero on a failed later page;
  - that a tag creation's `before` is forty zeros (the router's `full` routing of the first tag depends on it only when the tag's commit predates the new router);
  - a `branches:` filter on the `workflow_run` trigger in place.
- The tags-only mode has run green on real tag runs in downstream projects since 21-23 Nov 2026 (tag verdict, `make all` and `make harness`), and the on-demand run has been dispatched for pull requests, failing when dispatched without a `pull_request` number; § Tags only, with a merge lock, Known limits, lists what is read from GitHub's documentation.
- Downstream projects have run real tags; this repository has not. The first tag of each other declaring project is still the canary.

## Turning the module off

If `skip_pull_requests` is set, remove it first, following § Tags only, with a merge lock (Turning it off), so that pull requests run `gate.yml` again. Then remove the block, then re-render, then answer off. Otherwise `gate.yml` keeps a `tag verdict` that calls a script the sync withheld, and every tag is red. That fails closed and is never a false green; the renderer does not refuse it. A deploy calling `ci-tag` stops deploying.
