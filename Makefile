# The gate. `make all` is what authorises a commit (AGENTS.md § Gate) and what
# CI calls — the same target, so the two cannot drift.
#
# Every target carrying `$(call todo,…)` fails until it is filled in. That is
# deliberate: a gate that silently passes because nobody wrote it yet is
# precisely the "unrun gate reported as green" this repo cares most about
# preventing. A red `make all` on a fresh clone is the correct answer to "is this
# project's gate ready?".
#
# `harness` is the exception and needs nothing filled in: it runs this repo's own
# guard suites, which travel into every copy, so it is green from day one.
#
# Replace each `$(call todo,…)` with the real command. Delete a target only if
# the project genuinely has no such step, and remove it from PARALLEL in the same
# edit.
#
# This file is the project's: oss-skeleton seeds it once and never touches it
# again. The machinery — `all`, `gate-ready`, `doctor`, `harness` — lives in
# skeleton.mk, which `.skeleton/sync` owns and updates.

include skeleton.mk

# A project check `make doctor` runs after its own, as its own `sh -c` program:
# it prints its own ✗ / · lines and a non-zero exit fails doctor. make reads it
# first, so a shell `$` is written `$$` and a `#` ends it. One line only — a
# multi-line `define` breaks doctor itself; anything longer goes in a script
# the hook names. For example, a fresh clone whose dependencies are not
# installed:
# DOCTOR_HOOK = [ -d node_modules ] || { echo "✗ deps not installed: run <install deps>"; exit 1; }

.PHONY: lint types test coverage iac

# --- parallelism ------------------------------------------------------------
#
# The gate runs once per commit, so the one thing worth optimising is how long
# that once takes. Everything that can share the machine does.
#
# PARALLEL holds the targets that contend for nothing. Move a target OUT of it
# the moment it fights over a real resource — a fixed port, a test database, a
# shared build directory, a lockfile. Two targets writing the same path do not
# fail cleanly; they fail intermittently, which is worse than failing slowly.
#
# `test` is absent on purpose: `coverage` runs the same suite with the threshold
# attached, so listing both would run it twice. `test` stays for the tight loop
# of pipeline step 3, where the coverage pass is dead weight.
#
# `harness-linux` is the guard suites (`make harness`) run under Linux: natively
# on a Linux host, in a pinned ubuntu container elsewhere, because the two
# kernels disagree on limits a guard can hit. The guards are code in this repo
# too, and they travel into every clone; their suites use mktemp and contend
# for nothing.
PARALLEL = harness-linux lint types coverage iac

## lint: style and static checks
lint:
	$(call todo,<lint cmd>)

## types: type checking
types:
	$(call todo,<typecheck cmd>)

## test: the full suite, hermetic — no real network, no real model calls
test:
	$(call todo,<test cmd>)

## coverage: the suite plus the 80% floor, enforced by the runner itself
coverage:
	$(call todo,<coverage cmd — configure the threshold in the runner, not here>)

## iac: terraform fmt -check -recursive, and nothing else — no validate, which needs init and the network
## A filled one fails when the terraform CLI is absent, never warns: a warning exits 0, so CI's
## job and the lane's per-target runner would report green over a check that never ran.
iac:
	$(call todo,<terraform fmt -check -recursive, failing when the CLI is missing — or delete this target>)
