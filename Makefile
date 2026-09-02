# The gate. `make all` is what authorises a commit (AGENTS.md § Gate) and what
# CI calls — the same target, so the two cannot drift.
#
# Every target below fails until it is filled in. That is deliberate: a gate that
# silently passes because nobody wrote it yet is precisely the "unrun gate
# reported as green" this repo cares most about preventing. A red `make all` on a
# fresh clone is the correct answer to "is this project's gate ready?".
#
# Replace each `$(call todo,…)` with the real command. Delete a target only if
# the project genuinely has no such step, and remove it from `all` in the same
# edit.

.PHONY: all lint types test coverage iac

todo = @printf '\033[31mmake %s is not configured yet.\033[0m\nFill it in: %s\nSee AGENTS.md § Gate.\n' "$@" "$(1)" >&2; exit 1

## all: the gate — every step below, in order, stopping at the first failure
all: lint types test coverage iac
	@printf '\033[32mgate: all steps passed\033[0m\n'

## lint: style and static checks
lint:
	$(call todo,<lint cmd>)

## types: type checking
types:
	$(call todo,<typecheck cmd>)

## test: the full suite, hermetic — no real network, no real model calls
test:
	$(call todo,<test cmd>)

## coverage: 80% floor on lines and branches, enforced by the runner itself
coverage:
	$(call todo,<coverage cmd — configure the threshold in the runner, not here>)

## iac: terraform fmt -check and validate
iac:
	$(call todo,<terraform fmt -check + validate, or delete this target>)
