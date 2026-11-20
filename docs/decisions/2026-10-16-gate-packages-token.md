# The gate's token for private packages

A project whose dependencies include a private npm package on GitHub Packages
could not run its gate: the registry needs a token for every install, and
`gate.yml` gives the gate job none.

## What was decided

One `run` step may carry `"packages_token": true`. The renderer gives that step
the run's `GITHUB_TOKEN` in `GITHUB_PACKAGES_TOKEN`, and the gate job
`packages: read`. The project's install line hands it to pnpm through
`pnpm_config_//npm.pkg.github.com/:_authToken`, in the environment of that one
command (docs/project-json.md § Private packages for the gate).

## What was tried first, and why it went

The first plan wrote the token into the runner's user npm config before the
toolchain steps and deleted the line before `make all`, to keep it away from
the pull request's tests. Codex's challenge showed that is no boundary: the
pull request's code already runs in the gate job before any toolchain step —
`make -s gate-ready` reads its Makefile — and can leave a process behind that
copies the file. Deleting a line does not revoke a token copied before. It also
broke a project that sets `actions/setup-node`'s `registry-url`, which points
the user config elsewhere.

The environment variable needs no file, cannot be redirected to another host
(the host is in its name), and makes no promise the job cannot keep.

## The cost, accepted and written down

Any code in the gate job can obtain the token while the job runs. It is
read-only, and reads every package the repository was granted. It is opt-in,
one step at most, and the structural check refuses any wider shape. A public
repository whose private packages must stay private should not turn it on.
