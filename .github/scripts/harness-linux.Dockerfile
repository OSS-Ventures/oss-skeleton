# The image .github/scripts/harness-linux runs `make harness` in on a host
# that is not Linux: the Ubuntu release gate.yml's `ubuntu-latest` runs the
# harness job on (ubuntu-24.04), pinned by its multi-arch index digest so a
# laptop on arm64 and a runner on amd64 resolve one release. The packages are
# what the suites need beyond the base image and nothing else: the
# interpreter and PyYAML for the workflow checkers, ruff (pinned to the
# version gate.yml installs) for the Python lint, jq for the hooks, git for
# every fixture repository, and make for the target itself. Unpinned, like
# the runner's own: the point is the kernel's and coreutils' behaviour, not a
# package version. No Node: nothing `make harness` runs here executes it.
FROM ubuntu:24.04@sha256:534baea6a22c03a63003dbc8dbe78fe34bc0d7e595d9a9dc9834884ff530eb55
RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        python3 python3-yaml python3-pip jq git make ca-certificates \
    && python3 -m pip install --quiet --disable-pip-version-check --target /opt/harness-ruff ruff==0.17.0 \
    && rm -rf /var/lib/apt/lists/*
# ruff lives in a directory of its own and is found through HARNESS_RUFF, as in gate.yml.
ENV HARNESS_RUFF=/opt/harness-ruff/bin/ruff
