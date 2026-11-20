# The on-demand gate run's token for private packages

In the tags-only mode (`release_tags.skip_pull_requests`) the on-demand run of
`gate-on-demand.yml` held no token at all, so a project whose tests install
private packages failed it every time. Pull requests of robots, heads edited on
GitHub's site and heads from a machine without Docker stayed blocked by the
merge lock.

## What was decided

- **A key, `release_tags.on_demand_packages_token`.** A project accepts in
  writing that the on-demand run hands the run's own read-only `GITHUB_TOKEN`
  to its `make all` job, as `gate.yml` already does. Without the key every job
  renders as before and the run fails closed.
- **The same step, the same grant.** The one `packages_token` step gets the env
  through the renderer's own path, and the `gate` job (each `gate-shard` leg)
  gets `packages: read`. The key needs `skip_pull_requests` and a
  `packages_token` step.
- **A fork's head never receives it.** With the key on, `gate-on-demand resolve`
  refuses a pull request whose head repository is not this one (a null one
  included), right after the pull request read and before any read of the head's content. A
  dispatch runs in the base repository with the base's token, so GitHub's own
  rule for a fork's pull request does not apply: the refusal is the boundary. A
  fork's pull request takes the local gate. The grant is read from the workflow
  that is running, so the run refuses when that workflow and `project.json`
  disagree on it, and the fork refusal is decided from the workflow that is
  running. The grant is recognised by the rendered form of a job's permission
  entry; a hand-edited workflow that grants in another YAML spelling is not
  recognised, and rendered files are never hand-edited.

## What the experiment showed

On 2026-11-20, on two throwaway private repositories of the organisation, since
deleted with the package: a hand-dispatched workflow whose job holds
`permissions: contents: read, packages: read` read a private npm package with
the run's own token in the repository that has access to it (`npm view`
answered the version), and was refused in the other repository (`403 …
permission_denied: read_package`). The first repository had access because it
had published the package. Access granted through the package's Manage Actions
access setting was not tried, and is expected to behave the same.

Not observed: that a repository granted through Manage Actions access reads
the package on a dispatch; that a robot-authored pull request's run of
`gate.yml` receives `packages: read`; whether the token also reads
organisation packages of internal visibility that were never granted; that the
pulls API gives a null head repository for a deleted fork (the refusal fails
closed either way).

## The cost, accepted and written down

Any code in the gate job can obtain the token while the job runs: the pull
request's own Makefile (read by `make -s gate-ready` before any toolchain step),
its pinned actions, an install script. It is read-only, `contents` and
`packages`, and reads every package the repository was granted. The permission
is the job's, so with shards every leg holds it, a leg whose profile has no
`packages_token` step included. The project that turns the key on takes that
risk; a project reading its packages through a stored token today first grants
its repository access to each package.

Turning the key on or off changes the rendered workflow, so that pull request
cannot be gated on demand (the run refuses a head whose workflow differs from
the default branch's) and takes the local gate or the administrator bypass.
Every project's rendered header changes at its next sync, the key off included.

## Rejected

- **Plain parity with no key**: a sync would hand the token on the next
  dispatch to a project that never accepted it, and `resolve` would have no
  fact to refuse a fork's head on.
- **A token stored in the repository's secrets**: long-lived, usable from
  anywhere once read by a pull request's code, and scoped to whoever created
  it. The run's own token dies with the job and reads only what the repository
  was granted.
- **Secrets for heads pushed by people with write access only**: GitHub exposes
  no per-commit pusher, and anyone with write access can already obtain the same
  token by pushing a branch with a workflow.
- **A conditional `env` on the step for trusted heads**: the pull request's code
  runs in the job before that step, so only the job's permission is a boundary.
- **A GitHub environment with required reviewers**: the dispatcher already has
  write access, so it adds no check, and it needs per-project setup.
- **A job that restores packages for the candidate job**: the candidate's
  lockfile chooses what is fetched, and the hand-over needs an artifact or a
  cache the suite refuses.
