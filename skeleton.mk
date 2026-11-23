# The skeleton's half of the gate — `all`, `gate-ready`, `doctor`, `harness`.
# Owned by oss-skeleton and overwritten by `.skeleton/sync`: never edit it in a
# project, the next sync reverts it and `make harness` flags the edit first.
# The project's half — PARALLEL and the targets it lists — is the Makefile that
# includes this file (AGENTS.md § Gate).

.PHONY: all gate-shard gate-targets help doctor gate-ready flake-ready flake-check whole-gate-env harness harness-native-ok harness-docs harness-linux skeleton-render skeleton-update skeleton-update-prepare lot lot-list lot-remove agents-eval artifact-port-browser check-docs check-actions catalogue-profiles

# The path this file was included by: the probe below runs it alone.
SKELETON_MK := $(lastword $(MAKEFILE_LIST))

todo = @printf '\033[31mmake %s is not configured yet.\033[0m\nFill it in: %s\nSee AGENTS.md § Gate.\n' "$@" "$(1)" >&2; exit 1

# The skeleton's own gate. In oss-skeleton itself (read off its origin remote by
# .github/scripts/is-skeleton, never off the file's presence: a template copy
# holds .skeleton/self.mk until its first sync removes it) .skeleton/self.mk
# declares what `make all` runs, because the seeded Makefile's placeholders are
# the project's to fill. Anywhere is-skeleton cannot say yes, no git or no
# origin included, nothing is read and the placeholders refuse as they do in a
# project. Immediate, so the one process runs once per make parse; `override`, so
# neither the environment (-e) nor the command line can say yes.
override SKELETON_SELF := $(shell bash .github/scripts/is-skeleton . >/dev/null 2>&1 && echo y)
ifneq ($(SKELETON_SELF),)
-include .skeleton/self.mk
endif

JOBS ?= $(shell (command -v nproc >/dev/null 2>&1 && nproc) || sysctl -n hw.ncpu 2>/dev/null || echo 4)

# What make itself knows of the rules, never a guess at the Makefile's text:
# `make -pq :` prints its rule database without running a recipe (a remake of
# an included makefile still runs, as on any make invocation), and
# .github/scripts/gate-rules.awk reads it — the format, and what each answer
# line means, are in that script. LC_ALL=C keeps the database's headings in
# English. SKELETON_RULE_SCAN stops the scan's own make, which parses the same
# Makefile, from scanning again; it is honoured only when that make's goal is
# exactly `:`, which no real run asks for, so one left in a caller's
# environment cannot empty the answer of a real run. Recursively expanded, so
# only a target that reads it pays for it, and `eval` keeps the answer for the
# rest of this make.
RULE_SCANNING = $(and $(SKELETON_RULE_SCAN),$(filter :,$(MAKECMDGOALS)))
RULE_SCAN = $(eval RULE_SCAN := $(if $(RULE_SCANNING),,$(shell LC_ALL=C SKELETON_RULE_SCAN=1 $(MAKE) -pq : 2>/dev/null | awk -v want='$(PARALLEL)' -f .github/scripts/gate-rules.awk)))$(RULE_SCAN)
# Which targets still carry a placeholder, and which of those `all` would run —
# a gate target whose own recipe, or one it reaches, is still `todo`. `test` is
# not in PARALLEL, so an unfilled `test` does not make the gate unready — and CI
# must not skip a configured `make all` because of it.
UNFILLED = $(sort $(patsubst U:%,%,$(filter U:%,$(RULE_SCAN))))
UNFILLED_IN_GATE = $(strip $(foreach w,$(PARALLEL),$(filter $(w),$(patsubst T:%,%,$(filter T:%,$(RULE_SCAN))))))

# The flake check's one project target, read the same way, on its own: it is
# never in PARALLEL, so the gate's scan does not ask about it. S: says the
# Makefile has a rule for it at all, which a project synced before it lacks.
# With the tdd module off the rule is not the project's, so CI's job skips.
FLAKE_TARGET = test-changed
FLAKE_SCAN = $(eval FLAKE_SCAN := $(if $(RULE_SCANNING),,$(shell LC_ALL=C SKELETON_RULE_SCAN=1 $(MAKE) -pq : 2>/dev/null | awk -v want='$(FLAKE_TARGET)' -f .github/scripts/gate-rules.awk)))$(FLAKE_SCAN)
FLAKE_PROBLEM = $(if $(call module_on,tdd),$(if $(filter S:$(FLAKE_TARGET),$(FLAKE_SCAN)),$(if $(filter T:$(FLAKE_TARGET),$(FLAKE_SCAN)),still a placeholder: $(FLAKE_TARGET)),the Makefile has no $(FLAKE_TARGET) target — copy it from oss-skeleton's seeded Makefile and fill it in (docs/sync.md)),module tdd is off in .skeleton/project.json, so no-flaky-tests is not this project's rule (docs/sync.md))

# --output-sync arrived in GNU make 4.0. macOS ships 3.81, where parallel output
# interleaves line by line and a failure is genuinely hard to read. Detected
# rather than assumed; `brew install make && gmake all` is the way to get it.
OUTPUT_SYNC := $(shell $(MAKE) --help 2>/dev/null | grep -q output-sync && echo --output-sync=target)

# Every target that reads PARALLEL refuses it empty, undefined, holding a word
# that is not a plain target name, naming `all`, or naming a word `make all`
# would pass over doing nothing (a phony name with no explicit rule, an existing
# path with no rule) — all but gate-ready, below.
# `all` hands PARALLEL to a
# recursive $(MAKE) as its goals: with none — empty, or only a variable
# assignment or a flag like `X=1` or `-k` — that make runs the default goal,
# which is `all` again (a recursion) when the include comes first, or else the
# project's first target, after which `all` printed that every step passed.
# And `gate-ready` would call a gate with no target in it ready, which
# gate.yml reads (AGENTS.md § Gate).
PARALLEL_EMPTY = PARALLEL is empty: list your gate targets in the Makefile — AGENTS.md § Gate
PARALLEL_NOT_PLAIN = PARALLEL holds a word that is not a plain target name — a letter or digit, then letters, digits, dots, underscores or dashes — so make all would not run what it lists: list your gate targets alone — AGENTS.md § Gate
PARALLEL_SELF = PARALLEL names all, so make all would run itself: list your gate targets instead — AGENTS.md § Gate
# A plain target name: nothing left of the word once every NAME_CHARS
# character is dropped, and no leading . _ -.
NAME_CHARS = a b c d e f g h i j k l m n o p q r s t u v w x y z A B C D E F G H I J K L M N O P Q R S T U V W X Y Z 0 1 2 3 4 5 6 7 8 9 . _ -
drop_chars = $(if $(2),$(call drop_chars,$(subst $(firstword $(2)),,$(1)),$(wordlist 2,$(words $(2)),$(2))),$(1))
not_plain = $(strip $(foreach w,$(1),$(if $(call drop_chars,$(w),$(NAME_CHARS))$(filter .% _% -%,$(w)),$(w))))
# Two rule-less words that `make all` passes over are certain, and refused:
# a phony name with no recipe and no prerequisite (a ghost left in .PHONY: make
# does no implicit-rule search for a phony name, so it prints "Nothing to be
# done"), which gate-rules.awk says (G:) off the one RULE_SCAN; and a word with
# no rule at all (no S: or G:) that names an existing path, which make reports
# as up to date. $(wildcard) asks the file system, never make with the words as
# goals: that would run any $(MAKE) or + recipe line. A word with no rule and
# no such path is left to make, which fails on it unless a pattern rule or
# .DEFAULT can run it. A non-phony word with a recipe that names an existing
# path is an uncaught residual (make skips it as up to date). The verdicts are
# exact for the rule database scanned with the goal `:`; a Makefile whose rules
# depend on MAKECMDGOALS or MAKELEVEL can differ in the gate's own sub-make
# (scanning with MAKECMDGOALS=': $(PARALLEL)' would narrow it, and is not done).
# Read only once the words are plain, so the scan is handed nothing odd.
PARALLEL_GHOSTS = $(patsubst G:%,%,$(filter G:%,$(RULE_SCAN)))
PARALLEL_PATHS = $(strip $(foreach w,$(PARALLEL),$(if $(filter S:$(w) G:$(w),$(RULE_SCAN)),,$(if $(wildcard $(w)),$(w)))))
PARALLEL_GHOST = PARALLEL names $(PARALLEL_GHOSTS), which has no explicit rule (phony, with no recipe and no prerequisite, or only a pattern rule behind it), so make all would pass over it doing nothing: give it an explicit recipe, or take it out of .PHONY or out of PARALLEL — AGENTS.md § Gate
PARALLEL_PATH = PARALLEL names $(PARALLEL_PATHS), an existing file or directory with no explicit rule, so make all may call it up to date and pass over it: give it a recipe and list it in .PHONY, or take it out of PARALLEL — AGENTS.md § Gate
PARALLEL_PROBLEM = $(if $(strip $(PARALLEL)),$(if $(call not_plain,$(PARALLEL)),$(PARALLEL_NOT_PLAIN),$(if $(filter all,$(PARALLEL)),$(PARALLEL_SELF),$(if $(PARALLEL_GHOSTS),$(PARALLEL_GHOST),$(if $(PARALLEL_PATHS),$(PARALLEL_PATH))))),$(PARALLEL_EMPTY))
need_parallel = $(if $(PARALLEL_PROBLEM),@printf '%s\n' '$(PARALLEL_PROBLEM)' >&2; exit 1)

# Set on the recursive make `all` starts, and so seen again only when that
# make reaches `all` once more — a target in PARALLEL that depends on `all`.
# Unexported, so it never reaches a target's recipes.
unexport SKELETON_IN_GATE
REENTRY = make all was reached again from inside the gate — a target PARALLEL lists depends on all: list your gate targets instead — AGENTS.md § Gate
need_fresh = $(if $(SKELETON_IN_GATE),@printf '%s\n' '$(REENTRY)' >&2; exit 1)

# The modules this project turned on, read from .skeleton/features (the
# catalogue's reader; which module owns what is .skeleton/catalogue.json).
# Lazy as RULE_SCAN is, so only a target that asks pays for the python3 run,
# and once. A failure — or an answer with no module in it — leaves the
# sentinel, and need_features refuses with the reason `features check` gives.
# No .skeleton/features at all, as in a project synced before the catalogue,
# is every module on.
FEATURES_CLI = .skeleton/features
FEATURES_PRESENT = $(wildcard $(FEATURES_CLI))
SKELETON_FEATURES = $(eval SKELETON_FEATURES := $(if $(FEATURES_PRESENT),$(or $(shell python3 -I $(FEATURES_CLI) selected 2>/dev/null || printf __FEATURES_ERROR__),__FEATURES_ERROR__),__ALL_MODULES__))$(SKELETON_FEATURES)
# module_on <slug>: non-empty when the module is on.
module_on = $(or $(filter __ALL_MODULES__,$(SKELETON_FEATURES)),$(filter $(1),$(SKELETON_FEATURES)))
FEATURES_UNREADABLE = ✗ .skeleton/features could not report which modules are on, so make $@ does not run: the reason is above
need_features = $(if $(findstring __FEATURES_ERROR__,$(SKELETON_FEATURES)),@python3 -I $(FEATURES_CLI) check >&2; printf '%s\n' '$(FEATURES_UNREADABLE)' >&2; exit 1)
# need_module <slug>: a target that belongs to one module refuses while it is off.
need_module = $(if $(call module_on,$(1)),,@printf '%s\n' 'make $@ is off here: module `$(1)` is deselected in .skeleton/project.json (docs/sync.md § Modules)' >&2; exit 1)

# The gate is attested (gate-attest) only when the whole of it truly ran: the
# project's own PARALLEL, not one overridden by the environment (-e), no variable
# at all on the command line (MAKEOVERRIDES: `COVERAGE_MIN=0` reaches the project's
# targets as surely as PARALLEL=), and no -i, which would let a failed target exit 0
# (the short flags are the words of MAKEFLAGS that are neither a --long option nor a
# VAR=value). $$PPID in both recipe lines is this make process, one run id for begin
# and record.
ATTEST_WHOLE_GATE = $(and $(or $(filter file,$(origin PARALLEL)),$(and $(SKELETON_SELF),$(filter override,$(origin PARALLEL)))),$(if $(strip $(MAKEOVERRIDES)),,y),$(if $(findstring i,$(filter-out --% %=%,$(MAKEFLAGS))),,y))

## whole-gate-env: writes y to the file SKELETON_GATE_OUT names (as gate-targets does, never stdout, which a Makefile
## printing while it parses would contaminate) when this make run is one the gate may record (ATTEST_WHOLE_GATE above),
## and nothing otherwise (-i would ignore an exit status): local-gate asks it before it records a passed flake check
whole-gate-env:
	@test -n "$$SKELETON_GATE_OUT" || { echo 'SKELETON_GATE_OUT is not set: name the file whole-gate-env writes' >&2; exit 1; }
	@printf '%s' '$(ATTEST_WHOLE_GATE)' > "$$SKELETON_GATE_OUT"

## all: the gate — every step, in parallel where possible
all:
	$(need_parallel)
	$(need_fresh)
	@$(if $(ATTEST_WHOLE_GATE),[ ! -f .github/scripts/gate-attest ] || bash .github/scripts/gate-attest begin --run $$PPID || :,:)
	@SKELETON_IN_GATE=1 $(MAKE) $(OUTPUT_SYNC) -j$(JOBS) $(PARALLEL)
	@$(if $(ATTEST_WHOLE_GATE),[ ! -f .github/scripts/gate-attest ] || bash .github/scripts/gate-attest record --run $$PPID || :,:)
	@printf '\033[32mgate: all steps passed\033[0m\n'

# One shard of the gate: gate.yml's gate-shard legs each run a slice of what
# `all` runs. The slice arrives in the environment, never on the command line:
# a command-line variable travels on to every recursive make through
# MAKEFLAGS, where a target of the gate would see it, and `unexport` keeps the
# environment copy from reaching them too. Every word must be one of PARALLEL's
# own, so a leg can only run what `all` would, and each at most once.
# GNU make (3.81 and 4.x) reports an unset variable `unexport` names as origin `file`, so an
# empty one is the unset case and only a non-empty `file` value is a Makefile assignment.
# Under `make -e` the environment's value wins over a Makefile assignment and the origin
# is `environment override` (hence `firstword`), which is the matrix's value and is accepted.
unexport SKELETON_GATE_TARGETS
SHARD_EMPTY = SKELETON_GATE_TARGETS is empty: gate-shard runs the targets a shard of project.json lists — AGENTS.md § Gate
SHARD_ORIGIN = SKELETON_GATE_TARGETS came from $(origin SKELETON_GATE_TARGETS), not the environment: a command-line value reaches every recursive make, and a Makefile or override assignment beats what the matrix handed over — set it in the environment only — AGENTS.md § Gate
SHARD_NOT_PLAIN = SKELETON_GATE_TARGETS holds a word that is not a plain target name, or names all — AGENTS.md § Gate
SHARD_UNKNOWN = SKELETON_GATE_TARGETS names targets PARALLEL does not list: $(filter-out $(PARALLEL),$(SKELETON_GATE_TARGETS)) — a shard runs only what make all would, AGENTS.md § Gate
SHARD_REPEATED = SKELETON_GATE_TARGETS lists a target twice — AGENTS.md § Gate
SHARD_PROBLEM = $(if $(or $(filter-out environment undefined file,$(firstword $(origin SKELETON_GATE_TARGETS))),$(and $(filter file,$(origin SKELETON_GATE_TARGETS)),$(strip $(SKELETON_GATE_TARGETS)))),$(SHARD_ORIGIN),$(if $(strip $(SKELETON_GATE_TARGETS)),$(if $(or $(call not_plain,$(SKELETON_GATE_TARGETS)),$(filter all,$(SKELETON_GATE_TARGETS))),$(SHARD_NOT_PLAIN),$(if $(filter-out $(PARALLEL),$(SKELETON_GATE_TARGETS)),$(SHARD_UNKNOWN),$(if $(filter-out $(words $(SKELETON_GATE_TARGETS)),$(words $(sort $(SKELETON_GATE_TARGETS)))),$(SHARD_REPEATED)))),$(SHARD_EMPTY)))
need_shard = $(if $(SHARD_PROBLEM),@printf '%s\n' '$(subst ','\'',$(SHARD_PROBLEM))' >&2; exit 1)

## gate-shard: one shard of the gate — the targets SKELETON_GATE_TARGETS names (a
## subset of PARALLEL, set in the environment), run in parallel as `all` runs them
gate-shard:
	$(need_parallel)
	$(need_fresh)
	$(need_shard)
	@# env -u: a project that re-exports the selector after including this file must not hand it to the targets
	@SKELETON_IN_GATE=1 env -u SKELETON_GATE_TARGETS $(MAKE) $(OUTPUT_SYNC) -j$(JOBS) $(SKELETON_GATE_TARGETS)
	@printf '\033[32mgate: the shard passed\033[0m\n'

## gate-targets: write PARALLEL's targets, one per line, to the file SKELETON_GATE_OUT
## names — a file, never stdout, which a Makefile printing while it is parsed would
## contaminate. gate-partition holds project.json's shards to it.
gate-targets:
	$(need_parallel)
	@test -n "$$SKELETON_GATE_OUT" || { echo 'SKELETON_GATE_OUT is not set: name the file gate-targets writes — AGENTS.md § Gate' >&2; exit 1; }
	@printf '%s\n' $(PARALLEL) > "$$SKELETON_GATE_OUT"

## gate-ready: exit 0 when every target `all` runs is filled in. CI asks this
## before running the gate, so a skeleton's placeholders do not read as a failure
## and a configured project's gate cannot be skipped by an unrelated placeholder.
## It answers that question only: a PARALLEL that is broken is `all`'s to refuse,
## so CI runs `make all` and goes red on it — gate.yml reads
## every gate-ready refusal as "unfilled, skip", which would turn it green.
gate-ready:
	@test -z "$(UNFILLED_IN_GATE)" || { \
		printf 'gate not ready — still placeholders: %s\n' "$(UNFILLED_IN_GATE)" >&2; exit 1; }

## flake-ready: exit 0 when the Makefile's test-changed is there and filled in. CI's
## flake check asks this first, and skips with the reason when it is not.
flake-ready:
	$(need_features)
	@test -z "$(FLAKE_PROBLEM)" || { printf 'flake check not ready — %s\n' "$(FLAKE_PROBLEM)" >&2; exit 1; }

FLAKE_RED = a test that fails once in a few runs is a flake — docs/standards.md § TDD
# SKELETON_FLAKE_RUNS and SKELETON_FLAKE_BASE are read from the environment a
# command-line assignment puts them in, never spliced into the recipe by make,
# so neither can carry shell; the base is resolved to a commit id before git
# diff sees it. Neither reaches the project's test-changed: they leave
# MAKEOVERRIDES (so the sub-make's MAKEFLAGS) and the environment for that call.
FLAKE_NOT_PASSED = SKELETON_FLAKE_BASE SKELETON_FLAKE_RUNS
flake-check: MAKEOVERRIDES := $(filter-out $(addsuffix =%,$(FLAKE_NOT_PASSED)),$(MAKEOVERRIDES))
## flake-check: re-run the tests added or changed since SKELETON_FLAKE_BASE=<commit>,
## SKELETON_FLAKE_RUNS times (1 to 10, default 3), through the Makefile's test-changed; outside `all`
flake-check:
	@test -n "$$SKELETON_FLAKE_BASE" || { echo 'flake-check needs SKELETON_FLAKE_BASE=<commit>: the tests added or changed since it are re-run — docs/pipeline.md § Gate' >&2; exit 1; }; \
	base=$$(git rev-parse --verify --quiet --end-of-options "$$SKELETON_FLAKE_BASE^{commit}") || { printf 'flake-check: SKELETON_FLAKE_BASE=%s is not a commit\n' "$$SKELETON_FLAKE_BASE" >&2; exit 1; }; \
	runs=$${SKELETON_FLAKE_RUNS-3}; case "$$runs" in [1-9]|10) ;; *) printf 'flake-check: SKELETON_FLAKE_RUNS=%s is not an integer from 1 to 10\n' "$$runs" >&2; exit 1 ;; esac; \
	manifest=$$(mktemp) || exit 1; trap 'rm -f "$$manifest"' EXIT; \
	git diff --no-renames --diff-filter=AM --name-only -z "$$base" HEAD -- > "$$manifest" || { echo 'flake-check: git diff failed' >&2; exit 1; }; \
	if [ ! -s "$$manifest" ]; then echo "flake-check: no file added or changed since $$SKELETON_FLAKE_BASE — nothing to re-run"; exit 0; fi; \
	i=1; while [ "$$i" -le "$$runs" ]; do \
		printf 'flake-check: run %d of %d\n' "$$i" "$$runs"; \
		env -u SKELETON_FLAKE_BASE -u SKELETON_FLAKE_RUNS $(MAKE) --no-print-directory $(FLAKE_TARGET) CHANGED_FILE="$$manifest" || { printf 'flake-check: run %d of %d failed: %s\n' "$$i" "$$runs" '$(FLAKE_RED)' >&2; exit 1; }; \
		i=$$((i + 1)); \
	done; \
	printf '\033[32mflake-check: %d runs passed\033[0m\n' "$$runs"

# Claude Code reads AGENTS.md only through CLAUDE.md's `@AGENTS.md` import: a
# project's own CLAUDE.md without it leaves every rule unloaded, silently.
# The rule, a symlink to AGENTS.md included, is .github/scripts/claude-md-imports.
CLAUDE_MD_PROBLEM = CLAUDE.md is missing or does not import @AGENTS.md — Claude Code never loads this repo's rules: add a line holding @AGENTS.md to it (AGENTS.md § Which agents this supports)
# A filled gate one of whose CI jobs installs nothing: each job of gate.yml that
# runs make all (the one `make all` job, or every shard's leg) installs project.json's base, the shard's own
# profile, then gate, as the renderer's gate_leg_steps reads it (Maestro's own gate runs .maestro.yml's
# gate.setup, then gate.command). Exit 3 when one job installs nothing; a project.json missing or not the
# schema (an earlier one included), or no renderer, exits 1 and says nothing here: DOCTOR_SCHEMA reports it.
NO_GATE_TOOLCHAIN = { python3 -I -c 'import importlib.machinery as m, importlib.util as u, sys; sys.dont_write_bytecode = True; l = m.SourceFileLoader("render", ".skeleton/render"); r = u.module_from_spec(u.spec_from_loader("render", l)); l.exec_module(r); sys.exit(3 if not all(s for _, s in r.gate_leg_steps(r.load_config(".skeleton/project.json"))) else 0)' 2>/dev/null; [ $$? -ne 3 ]; }
NO_GATE_TOOLCHAIN_MSG = the gate is filled in, but .skeleton/project.json installs nothing on a job that runs it (a leg installs base, its shard's profile, then gate, and all are empty): CI runs the gate on a runner with no toolchain installed — add the setup steps there, then make skeleton-render (AGENTS.md § Port the skeleton into a project)
# make all runs harness-linux, which off Linux needs Docker and refuses without
# it; whether it can run is `harness-linux check`, the detection's one spelling.
NO_DOCKER_MSG = Docker not available: make all will refuse here (harness-linux needs it off Linux); start Docker before a local-gate run

# doctor's lines that belong to a module, printed only while it is on
# (.skeleton/catalogue.json says which module owns what).
DOCTOR_GUARDS = grep -q "block-secret-dump.py" .claude/settings.json 2>/dev/null || { echo "✗ .claude/settings.json does not register .claude/hooks/block-secret-dump.py — the secret-dump guard is installed and inert (docs/secret-dump-guard.md)"; fail=1; };
DOCTOR_MAESTRO_CONFIG = python3 .github/scripts/maestro-config-check --doctor || fail=1;
DOCTOR_MAESTRO_SPEC = python3 .github/scripts/spec-check --doctor || fail=1;
DOCTOR_CODEX = .claude/bin/codex-run check >/dev/null 2>&1 || { echo "✗ codex: $$(.claude/bin/codex-run check 2>&1 | tail -1) — codex-run and the plan gate cannot run (AGENTS.md § Setup)"; fail=1; };
DOCTOR_CODEGRAPH = [ -d .codegraph ] || echo "· codegraph init not run — pipeline step 0 falls back to grep";
DOCTOR_TERRAFORM = .claude/bin/tf-apply check >/dev/null 2>&1 || echo "· terraform or a sha256 tool missing — § Applying cannot run here";
DOCTOR_FLAKE = [ -z "$(FLAKE_PROBLEM)" ] || echo "· flake check: $(FLAKE_PROBLEM) — CI's flake check skips until it is";
DOCTOR_ECC = [ -d "$$HOME/.claude/rules/ecc" ] || echo "· ECC not installed — recommended, AGENTS.md § Install ECC";
# A signed docs_check derogation in .skeleton/project.json, named while it holds;
# one that does not read is docs-check's to fail, so doctor says nothing of it.
# printf, not echo: a sh whose echo expands backslashes would rewrite the reason.
# A project.json the renderer refuses (a v1 or v2 file with its hand edit, any other invalid file), in the renderer's own words.
DOCTOR_SCHEMA = if [ -f .skeleton/project.json ] && [ -x .skeleton/render ]; then schema_err=$$(.skeleton/render validate --config .skeleton/project.json 2>&1) || { printf '%s\n' "✗ $$schema_err"; fail=1; }; fi;
# need_features stops doctor when the features block cannot be read, so while it would, the schema refusal goes first: one line, the renderer's words.
DOCTOR_SCHEMA_FIRST = if [ -f .skeleton/project.json ] && [ -x .skeleton/render ]; then schema_err=$$(.skeleton/render validate --config .skeleton/project.json 2>&1) || printf '%s\n' "✗ $$schema_err"; fi
DOCTOR_DOCS_CEILINGS = docs_notice=$$(python3 -I .skeleton/render_docs.py --notice .skeleton/project.json 2>/dev/null) || docs_notice=; [ -z "$$docs_notice" ] || printf '· %s\n' "$$docs_notice";
# A selection that reads but does not hold together — a missing dependency, a
# revision ahead of the catalogue — is a ✗ with features check's last line.
DOCTOR_FEATURES = python3 -I $(FEATURES_CLI) check >/dev/null 2>&1 || { echo "✗ module selection: $$(python3 -I $(FEATURES_CLI) check 2>&1 | tail -1)"; fail=1; };
# A project with no usable lock skips every check that needs one, silently. The
# test promises only a regular file with a source line, never that it is current
# (sync --check's question); the skeleton itself, read off its origin, is exempt.
DOCTOR_LOCK = { [ -f .skeleton/lock ] && [ ! -L .skeleton/lock ] && grep -qE '^source [0-9a-f]{40}$$' .skeleton/lock; } || bash .github/scripts/is-skeleton . || { echo "✗ no .skeleton/lock: this copy was never synced, so make harness cannot tell an edited skeleton file — run its first sync with /skeleton-sync (docs/sync.md § Importing into an existing project)"; fail=1; };

# DOCTOR_HOOK runs as its own `sh -c` program, single-quoted here, so a
# one-line hook that does not parse fails alone and a `set -e` in it holds. A
# value with a newline in it (a multi-line `define`) is split by make into
# recipe lines and breaks doctor itself: one line, or a script the hook names. Never exported:
# an exported value would reach every recipe, the harness's own doctor
# fixtures among them.
DOCTOR_HOOK ?=
DOCTOR_HOOK_QUOTED = '$(subst ','\'',$(DOCTOR_HOOK))'

## help: every documented target, one per line
help:
	@awk '/^## [A-Za-z0-9_.-]+: / { name = $$2; sub(/:$$/, "", name); desc = $$0; sub(/^## [^:]*: /, "", desc); printf "%-18s %s\n", name, desc }' $(MAKEFILE_LIST)

## doctor: is this clone set up? Fails when not — make exits 2 — printing the lines to run.
## A project's own checks go in DOCTOR_HOOK, set in its Makefile (empty here).
## Setup, not gate — deliberately outside `all` (AGENTS.md § Setup).
doctor:
	$(if $(findstring __FEATURES_ERROR__,$(SKELETON_FEATURES)),@$(DOCTOR_SCHEMA_FIRST))
	$(need_features)
	@fail=0; \
	[ "$$(git config core.hooksPath)" = ".githooks" ] || { echo "✗ git config core.hooksPath .githooks   (main is unprotected until this runs)"; fail=1; }; \
	$(DOCTOR_LOCK) \
	bash .github/scripts/worktree-hooks . || fail=1; \
	command -v jq >/dev/null 2>&1      || { echo "✗ jq missing: every .claude/hooks guard fails open"; fail=1; }; \
	$(if $(call module_on,guards),$(DOCTOR_GUARDS)) \
	[ -z '$(PARALLEL_PROBLEM)' ] || { echo '✗ $(PARALLEL_PROBLEM)'; fail=1; }; \
	bash .github/scripts/claude-md-imports . || { echo "✗ $(CLAUDE_MD_PROBLEM)"; fail=1; }; \
	command -v python3 >/dev/null 2>&1 || { echo "✗ python3 missing: dangerous-actions-blocker keeps only its false positives"; fail=1; }; \
	(cd / && python3 -c 'import yaml') >/dev/null 2>&1 || { echo "✗ PyYAML missing (pip install pyyaml): the write boundary, spec-audit and maestro-config-check cannot read .maestro.yml"; fail=1; }; \
	$(DOCTOR_SCHEMA) \
	$(if $(call module_on,maestro),$(DOCTOR_MAESTRO_CONFIG)) \
	if [ -e .skeleton/settings-lift ] || [ -L .skeleton/settings-lift ]; then lifted=$$(.skeleton/settings-merge --lifted .skeleton/required-settings.json .skeleton/settings-lift $$([ -f .claude/settings.json ] && echo .claude/settings.json) 2>&1); lrc=$$?; if [ $$lrc -eq 3 ]; then echo "✗ .claude/settings.json could not be read to compare with the lift list: $$lifted"; fail=1; lifted=; elif [ $$lrc -ne 0 ]; then echo "✗ .skeleton/settings-lift: $$lifted"; fail=1; lifted=; fi; [ -z "$$lifted" ] || printf '%s\n' "$$lifted" | awk -F'\t' '{ printf "· lifted by .skeleton/settings-lift (the project decided this path is safe; applies to every matching path on this machine): %s", $$1; if ($$2 == "held") printf " — lifted, but still held in .claude/settings.json — delete it by hand to take effect"; printf "\n" }'; fi; \
	$(if $(call module_on,maestro),$(DOCTOR_MAESTRO_SPEC)) \
	$(if $(call module_on,codex),$(DOCTOR_CODEX)) \
	$(if $(FEATURES_PRESENT),$(DOCTOR_FEATURES)) \
	$(DOCTOR_DOCS_CEILINGS) \
	[ -z "$(UNFILLED_IN_GATE)" ] || echo "· gate targets still unfilled: $(UNFILLED_IN_GATE) — make all is red until they are"; \
	[ -z "$(filter-out $(PARALLEL) $(FLAKE_TARGET),$(UNFILLED))" ] || echo "· unfilled outside the gate: $(filter-out $(PARALLEL) $(FLAKE_TARGET),$(UNFILLED))"; \
	$(if $(call module_on,tdd),$(DOCTOR_FLAKE)) \
	[ -n "$(UNFILLED_IN_GATE)$(PARALLEL_PROBLEM)" ] || $(NO_GATE_TOOLCHAIN) || echo "· $(NO_GATE_TOOLCHAIN_MSG)"; \
	[ -z "$(filter harness-linux,$(PARALLEL))" ] || bash .github/scripts/harness-linux check >/dev/null 2>&1 || echo "· $(NO_DOCKER_MSG)"; \
	$(if $(call module_on,codegraph),$(DOCTOR_CODEGRAPH)) \
	$(if $(call module_on,terraform),$(DOCTOR_TERRAFORM)) \
	$(if $(call module_on,ecc),$(DOCTOR_ECC)) \
	$(if $(strip $(DOCTOR_HOOK)),sh -c $(DOCTOR_HOOK_QUOTED) || { echo "✗ DOCTOR_HOOK exited non-zero"; fail=1; };) \
	if [ "$$fail" -ne 0 ]; then exit 1; fi; \
	if [ -n "$(UNFILLED_IN_GATE)" ]; then echo "✓ clone is set up — the gate is not: make all stays red until the targets above are filled in"; else echo "✓ clone is set up"; fi

## skeleton-render: regenerate the rendered workflows from .skeleton/templates and
## .skeleton/project.json — the only way to change them; a hand edit fails make harness.
skeleton-render:
	@.skeleton/render --template-dir .skeleton/templates --config .skeleton/project.json --output-dir .

# The skeleton an update is fetched from: a fork overrides it in the project's
# Makefile, the environment or the command line. REF and SKELETON_REMOTE are read
# unexpanded ($(value)) and single-quoted, so both reach the shell as data. A
# $(...) written on make's own command line is expanded by make before any recipe
# runs: that is the caller's own shell, and no boundary of this target.
SKELETON_REMOTE ?= https://github.com/OSS-Ventures/oss-skeleton.git
SKELETON_REMOTE_QUOTED = '$(subst ','\'',$(value SKELETON_REMOTE))'
REF_QUOTED = '$(subst ','\'',$(value REF))'
SKELETON_UPDATE_CMD = .skeleton/update --remote $(SKELETON_REMOTE_QUOTED) --ref $(REF_QUOTED)

## skeleton-update: update this project from the skeleton commit REF=<40-hex sha>, no checkout beside it (docs/sync.md § Updating from a pinned skeleton commit)
skeleton-update:
	@$(SKELETON_UPDATE_CMD) .

## skeleton-update-prepare: place the skeleton tree for REF and write its path to the file SKELETON_UPDATE_OUT names, never stdout (docs/sync.md § Updating from a pinned skeleton commit)
skeleton-update-prepare:
	@test -n "$$SKELETON_UPDATE_OUT" || { echo 'SKELETON_UPDATE_OUT is not set: name the file the tree path is written into — docs/sync.md § Updating from a pinned skeleton commit' >&2; exit 1; }
	@$(SKELETON_UPDATE_CMD) --prepare "$$SKELETON_UPDATE_OUT" .

## harness-linux: `make harness` under Linux — natively on a Linux host, in a
## digest-pinned ubuntu:24.04 container elsewhere, refusing without Docker rather
## than falling back to this machine's kernel. What `make all` runs.
harness-linux:
	@bash $(CURDIR)/.github/scripts/harness-linux

# What `make harness` always runs, in a project as in the skeleton: the checks a
# project's own tree needs, none of them a suite of the skeleton's own tools.
# One quoted shell command each, all launched at once by .github/scripts/run-parallel.
# No `#` in the list (make carries a comment across a backslash continuation,
# dropping every entry after it; skeleton-mk.test.sh refuses it).
PROJECT_CHECK = \
	"bash -n .claude/hooks/dangerous-actions-blocker.sh && bash -n .claude/hooks/plan-challenge-gate.sh" \
	".skeleton/sync --check" \
	"bash .claude/bin/allowlist-reach --check" \
	"python3 .github/scripts/maestro-config-check" \
	"python3 -I .github/scripts/check-doc-links.py" \
	"python3 -I .github/scripts/gate-partition" \
	"bash .claude/bin/docs-check"

# The skeleton's own suites come from .skeleton/harness-suites.mk, which only the
# skeleton holds (manifest: skeleton-only): a project's list stays empty, and it
# may append its own after the include, `HARNESS_SUITES += "<command>"`
# (docs/sync.md § A harness suite reads no file the project owns).
# An assignment placed before the include of this file is wiped by the line below: its suite would
# never run, and harness-native-ok would call the harness native over it. Refuse it loudly.
$(if $(filter file,$(origin HARNESS_SUITES)),$(error HARNESS_SUITES is set before `include skeleton.mk` and is reset there, so that suite would never run: put `HARNESS_SUITES += "<command>"` after the include))
HARNESS_SUITES =
HARNESS_SLOW_FIRST =
# Required in the skeleton itself, where a deleted or renamed file would otherwise leave a green harness
# running no suite at all. Read in a template copy before its first sync (no lock yet), which still holds
# every suite. Never read in a project with a lock: its first sync removed the unchanged suites the file
# lists, and a copy of it the project edited, so kept, would launch scripts that are gone.
ifneq ($(SKELETON_SELF),)
$(if $(wildcard .skeleton/harness-suites.mk),,$(error .skeleton/harness-suites.mk is missing: oss-skeleton's own test suites are listed there, so make harness would run none))
include .skeleton/harness-suites.mk
else ifeq ($(wildcard .skeleton/lock),)
-include .skeleton/harness-suites.mk
endif
# What the suites file listed, and nothing a project appends after the include: the module filter of `harness`
# applies to these and to PROJECT_CHECK only, so a project's own suite is never dropped for naming a path an
# off module owns (a kept, edited copy of a module's test, say).
SKELETON_SUITES := $(HARNESS_SUITES)
# The entries the project appended: the words of HARNESS_SUITES past the skeleton's own.
HARNESS_OWN_SUITES = $(wordlist $(words x $(SKELETON_SUITES)),$(words $(HARNESS_SUITES)),$(HARNESS_SUITES))

# What launches the entries: overridable so a test can count them without
# starting hundreds of processes.
HARNESS_RUN = bash .github/scripts/run-parallel

# At most this many suites run at once (run-parallel's RUN_PARALLEL_JOBS, set
# for this run only): starting all of them on a 2-vCPU runner made each crawl.
# A project overrides it, `make harness HARNESS_JOBS=4`; 0 means all at once.
HARNESS_JOBS ?= 8

# Moves the HARNESS_SLOW_FIRST entries present in "$@" to its front, in that
# order, the rest keeping theirs. POSIX sh: positional rotation, and the front
# kept as newline-joined text so an entry holding spaces stays one argument.
HARNESS_REORDER = nl=$$(printf '\nx'); nl=$${nl%x}; front=; \
	for slow in $(HARNESS_SLOW_FIRST); do k=$$\#; \
	while [ $$k -gt 0 ]; do a=$$1; shift; k=$$((k - 1)); \
	if [ "$$a" = "$$slow" ]; then front="$$front$$slow$$nl"; else set -- "$$@" "$$a"; fi; done; done; \
	set -f; oldifs=$$IFS; IFS=$$nl; set -- $$front "$$@"; IFS=$$oldifs; set +f

## harness: the project check — `.skeleton/sync --check`, the doc checks pipeline step 6
## asks for and the config checks — plus the suites the project appended, all at once
## through run-parallel, which prints a progress line to stderr every
## RUN_PARALLEL_PROGRESS seconds and, run natively, keeps its logs when interrupted.
## The skeleton's own test suites run in the skeleton only. Filled in already;
## green on a fresh clone, and the one target CI can trust here.
# With .skeleton/features, every entry naming a file an off module withholds
# is dropped (`features suites`); the rest launch as listed.
# In gate.yml's make all job, which sets SKELETON_HARNESS_JOB=1, it runs
# nothing: that workflow's required `make harness` job runs it for the same
# commit on the same runner label. Only that exact value and only inside
# GitHub Actions, whose GITHUB_ACTIONS no step can rewrite, so a value left in
# a local shell skips nothing; `override`, so neither does a command-line or
# `make -e` HARNESS_HANDED_OFF.
override HARNESS_HANDED_OFF := $(shell [ "$$SKELETON_HARNESS_JOB" = 1 ] && [ "$$GITHUB_ACTIONS" = true ] && echo 1)
harness:
ifeq ($(HARNESS_HANDED_OFF),1)
	@echo "harness: gate.yml's make harness job runs the harness for this commit; not run twice"
else
	$(need_features)
	@$(if $(FEATURES_PRESENT),list=$$(python3 -I $(FEATURES_CLI) suites -- $(PROJECT_CHECK) $(SKELETON_SUITES)) || exit 1; eval "set -- $$list"; set -- "$$@" $(HARNESS_OWN_SUITES),set -- $(PROJECT_CHECK) $(HARNESS_SUITES)); $(HARNESS_REORDER); RUN_PARALLEL_JOBS=$(HARNESS_JOBS) $(HARNESS_RUN) "$$@"
endif

# Whether `harness` would run exactly what the skeleton's own rule runs: the project's `make -n harness` and
# the skeleton's alone (`-f skeleton.mk`, no Makefile of the project) must print the same command. The command
# expands PROJECT_CHECK, HARNESS_SUITES, HARNESS_RUN, HARNESS_REORDER, HARNESS_SLOW_FIRST, FEATURES_CLI and
# every prerequisite's recipe, whether they are set in a file, per target (`harness: HARNESS_SUITES += x`) or
# replaced, so any of them differing keeps the Docker path, as does an answer this cannot read.
# Nothing may run: `make -n` still executes a recipe line starting with `+` or naming $(MAKE), and a
# remake of an included makefile, so both runs get SHELL=true (every line, and every $(shell) of the
# parse, then does nothing, equally on both sides). stderr is dropped, its noise (a failing $(shell), a
# recipe overridden, --debug) is no difference; stdout stays, so a project's $(info) is a difference, a
# residual that fails safe to Docker. HARNESS_JOBS is a speed knob, pinned equal on both sides.
HARNESS_NATIVE_PROBE = t=$$(command -v true) && a=$$(LC_ALL=C $(MAKE) --no-print-directory -n harness HARNESS_JOBS=1 SHELL="$$t" 2>/dev/null) && b=$$(LC_ALL=C $(MAKE) --no-print-directory -n -f $(SKELETON_MK) harness HARNESS_JOBS=1 SHELL="$$t" 2>/dev/null) && [ -n "$$b" ] && [ "$$a" = "$$b" ]

## harness-native-ok: exits 0, printing nothing, when HARNESS_SUITES is empty, so `make harness` has
## no suite that needs Linux, and nothing hangs on the `harness` target beside the skeleton's own recipe,
## so harness-linux runs it here; non-zero otherwise (read with `make -s`)
harness-native-ok:
	@$(if $(strip $(HARNESS_SUITES) $(SKELETON_SUITES)),false,$(HARNESS_NATIVE_PROBE))

## harness-docs: the doc checks alone — what gate.yml's harness job runs when gate.route_harness finds
## a change that touches no harness input but a doc (docs/project-json.md § Routing the harness)
harness-docs:
	$(need_features)
	@python3 -I .github/scripts/check-doc-links.py
	@bash .claude/bin/docs-check

## lot: an isolated worktree for one lot — name=<slug> n=<1..9> [base=HEAD]
## (AGENTS.md pipeline step 1; .claude/bin/lot does the work)
lot:
	$(need_features)
	$(call need_module,lots)
	@.claude/bin/lot create "$(name)" "$(n)" $(base)

## lot-list: the lots still checked out, with their n and port offset
lot-list:
	$(need_features)
	$(call need_module,lots)
	@.claude/bin/lot list

## lot-remove: a merged lot's worktree and branch — name=<slug>
lot-remove:
	$(need_features)
	$(call need_module,lots)
	@.claude/bin/lot remove "$(name)"

## agents-eval: behavioural eval of Claude Code and Codex on the critical rules — real model calls, outside the gate; args="--client both --runs 3"
agents-eval:
	$(need_features)
	$(call need_module,agents-eval)
	@.claude/bin/agents-eval $(args)

## artifact-port-browser: the artifact-port extractor's browser suite and its bundle intake suite
## (bundle.test.sh needs node, which the harness image lacks, so it runs here) — needs node, Playwright and
## Chromium (PLAYWRIGHT_DIR=<dir holding node_modules>), so it is in no gate list (not `all`, not
## `harness`, not PARALLEL); its own workflow runs it, advisory. With the module off it says so and
## exits 0: there is nothing to run.
artifact-port-browser:
	$(need_features)
	@if [ ! -f .claude/skills/artifact-port/extract/collect.test.sh ]; then $(if $(SKELETON_SELF),printf '%s\n' 'make $@: the extractor suite .claude/skills/artifact-port/extract/collect.test.sh is missing from oss-skeleton itself' >&2; exit 1,printf '%s\n' 'make $@: skeleton only: the extractor suites run in oss-skeleton and are not shipped to projects (docs/sync.md § A harness suite reads no file the project owns)'; exit 0); fi; \
	$(if $(call module_on,artifact-port),rc=0; bash .claude/skills/artifact-port/extract/collect.test.sh || rc=$$?; bash .claude/skills/artifact-port/extract/bundle.test.sh || rc=$$?; exit $$rc,printf '%s\n' 'make $@: nothing to run: module `artifact-port` is deselected in .skeleton/project.json (docs/sync.md § Modules)')

## spec-check: the filing audit on an issue already filed — issue=<n> [ref=<commit>];
## read-only, audits HEAD of this checkout, or the commit ref names (.github/scripts/spec-check)
spec-check:
	$(need_features)
	$(call need_module,maestro)
	@.github/scripts/spec-check $(if $(ref),--ref "$(ref)") "$(issue)"

## check-docs: fail on a relative markdown link to a file that does not exist
check-docs:
	@python3 -I .github/scripts/check-doc-links.py

## check-actions: fail on an action not pinned to a SHA with a `# <tag>` comment;
## resolves each tag when gh is logged in, and says so when it is not (CI's
## gate.yml job passes --require-resolution)
check-actions:
	@bash .github/scripts/verify-action-pins.sh

## catalogue-profiles: every tested module profile, each a fresh project synced
## from this checkout, then its make harness and make doctor — skeleton only,
## outside the gate (.github/scripts/catalogue-profiles); profiles="<name>…" picks some
catalogue-profiles:
	@[ -f .github/scripts/catalogue-profiles ] || { printf '%s\n' 'make $@: skeleton only: the profiles are built from the skeleton checkout and are not shipped to projects (docs/sync.md § A harness suite reads no file the project owns)'; exit 0; }; \
	python3 -I .github/scripts/catalogue-profiles $(profiles)
