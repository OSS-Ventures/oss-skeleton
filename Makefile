# The gate. `make all` is what runs once before a pull request is marked ready
# (AGENTS.md § Gate) and what CI calls — the same target, so the two cannot drift.
#
# Every target carrying `$(call todo,…)` fails until it is filled in. That is
# deliberate: a gate that silently passes because nobody wrote it yet is
# precisely the "unrun gate reported as green" this repo cares most about
# preventing. A red `make all` on a fresh clone is the correct answer to "is this
# project's gate ready?".
#
# `harness` is the exception and needs nothing filled in: it runs the project check
# (`.skeleton/sync --check`, the doc checks, the config checks), so it is green from
# day one. The skeleton's own test suites run upstream only; a suite of this project's
# own goes after the include, `HARNESS_SUITES += "<command>"`
# (docs/sync.md § A harness suite reads no file the project owns).
#
# Replace each `$(call todo,…)` with the real command; the commented lines under
# each target are examples, one per stack. Delete a target only if the project
# genuinely has no such step — see the note above PARALLEL.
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

# Deleting a target (a project with no Terraform deletes `iac`) takes three
# edits: the target, its name in `.PHONY` below, and its name in PARALLEL. A
# name left in PARALLEL and in `.PHONY` with no target behind it is refused by
# `make all` and `make doctor`, naming it. Left in PARALLEL alone, it makes
# `make all` fail with "No rule to make target". `make gate-ready` still
# reports ready in both cases: CI then runs `make all` and goes red.
.PHONY: lint types test coverage iac test-changed

# --- parallelism ------------------------------------------------------------
#
# The gate runs once per pull request, just before ready, so the one thing worth
# optimising is how long that once takes. Everything that can share the machine does.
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
# `harness-linux` is `make harness` run under Linux: natively on a Linux host, in a
# pinned ubuntu container elsewhere, because the two kernels disagree on limits a
# suite can hit. With no suite of this project's own appended to HARNESS_SUITES it
# runs the project check right here, with no Docker. Its suites use mktemp and contend
# for nothing. In gate.yml's make all job it runs nothing: the required
# `make harness` job already runs them (docs/pipeline.md § Gate).
PARALLEL = harness-linux lint types coverage iac

## lint: style and static checks
lint:
# Python: ruff check .
# TypeScript: pnpm exec oxlint .   (a new project's default; ESLint where it also formats: docs/pipeline.md § TypeScript defaults for a new project. make does not put node_modules/.bin on PATH)
# Go: go vet ./...
	$(call todo,<lint cmd>)

## types: type checking
types:
# Python: mypy .
# TypeScript: pnpm exec tsc --noEmit   (TypeScript 7's native tsc, pnpm add -D typescript@7; typescript-eslint, Vue, Svelte, Astro, MDX and Angular templates stay on TypeScript 6 until 7.1: docs/pipeline.md § TypeScript defaults for a new project)
# Go: go build ./...
	$(call todo,<typecheck cmd>)

## test: the full suite, hermetic — no real network, no real model calls
test:
# Python: pytest
# TypeScript: pnpm exec vitest run
# Go: go test ./...
	$(call todo,<test cmd>)

## test-changed: the test files listed, NUL-delimited, in the file $(CHANGED_FILE) — the
## paths added, modified or renamed to since the pull request's base. `make flake-check`
## re-runs it SKELETON_FLAKE_RUNS times, in gate.yml's flake check job (docs/pipeline.md § Gate);
## never in PARALLEL. An empty list runs nothing and exits 0. The Python and TypeScript
## examples keep the list NUL-delimited, so a path with a space arrives whole.
test-changed:
# Python: grep -zE '(^|/)(test_[^/]*|[^/]*_test)\.py$$' "$(CHANGED_FILE)" | xargs -0r pytest
# TypeScript: grep -zE '\.(test|spec)\.[cm]?[jt]sx?$$' "$(CHANGED_FILE)" | xargs -0r pnpm exec vitest run
# Go (a test file is not a package: run the package directory each one sits in):
#   grep -zE '_test\.go$$' "$(CHANGED_FILE)" | xargs -0r -n1 dirname | sort -u | sed 's|^|./|' | xargs -r go test
	$(call todo,<run the test files listed NUL-delimited in CHANGED_FILE — nothing when it is empty>)

## coverage: the suite plus the 80% floor, enforced by the runner itself
coverage:
# Python (pytest-cov): pytest --cov=<package> --cov-branch --cov-fail-under=80   (a bare --cov counts the tests too)
# TypeScript: pnpm exec vitest run --coverage   (enforces only coverage.thresholds in the vitest config)
# Go (statements only: Go has no branch coverage, so § TDD's branch floor is not met — say so in § Project): go test -coverprofile=c.out ./... && go tool cover -func=c.out | awk '/^total:/ { sub("%", "", $$3); exit ($$3+0 < 80) }'
	$(call todo,<coverage cmd — configure the threshold in the runner, not here>)

## iac: terraform fmt -check -recursive, and nothing else — no validate, which needs init and the network
## A filled one fails when the terraform CLI is absent, never warns: a warning exits 0, so CI's
## job and Maestro's gate would report green over a check that never ran.
iac:
# bin=$$(python3 -I .skeleton/render_overrides.py --get terraform_binary .skeleton/project.json); command -v "$$bin" >/dev/null || { echo "$$bin missing" >&2; exit 1; }; "$$bin" fmt -check -recursive terraform
#   (the binary is overrides.terraform_binary, terraform when absent; name the config directory: from the root,
#   -recursive also walks both lot directories, worktrees/ and .worktrees/)
	$(call todo,<terraform fmt -check -recursive, failing when the CLI is missing — or delete this target>)
