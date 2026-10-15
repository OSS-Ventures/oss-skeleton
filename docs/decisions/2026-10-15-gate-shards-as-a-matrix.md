# Gate shards: a matrix with one aggregator

A project whose `make all` outgrew one runner needed to split it without
re-pointing branch protection, and without a second place that lists the gate's
targets.

## What was decided

`.skeleton/project.json` (schema v3) takes an optional `shards` list. Each
shard names a slice of `PARALLEL`'s targets; `gate.yml` renders a `gate-shard`
matrix job with one leg per shard, each running `make gate-shard`. The `gate`
job keeps the name `make all`, `needs` the matrix, runs under `always()` and
passes only when every leg succeeded. Without `shards`, `gate.yml` is unchanged.

## Why a matrix with one aggregator

Branch protection requires checks by job name. Matrix legs are named per leg,
so requiring them would tie the protection rule to the shard list, and adding a
shard would leave the new leg unrequired until someone edited the rule. An
aggregator named `make all` keeps the one required name the rule already holds.
It runs under `always()` because a job whose dependency failed is skipped by
default, and a skipped required check reads as passing to some settings.
The legs' `fail-fast` is off so one failure does not hide the others. An
unfilled gate's legs skip their steps and succeed, so the aggregator is green
on a fresh copy exactly as the single job was.

## Why the targets come only from the environment

Two failures were seen in review, one of each way a value can reach make:

- A variable given on the command line travels in `MAKEFLAGS` into every
  recursive make, so a gate target running its own submake would see the
  selector too.
- An assignment inside a Makefile beats the environment, so a project that set
  the selector itself would silently override what the matrix handed over.

`gate-shard` therefore reads `$(origin SKELETON_GATE_TARGETS)` and refuses
anything but the environment (an empty variable is the unset case; under
`make -e` the environment's value is accepted), `unexport`s the variable for
its own recipes, and starts the shard's make with `env -u` so a project that
re-exports it does not hand it on either. The workflow passes the value through
the step's `env`, never into the script text, so the matrix cannot write shell.

## Why the target list is written to a file

`gate-partition` needs `PARALLEL`'s words to hold the shards to them.
`make gate-targets` writes them to the file `SKELETON_GATE_OUT` names. Printing
them to stdout was rejected: a Makefile that prints while it is parsed (an
`$(info)` in a project's own file) puts its text in the same stream, and the
partition check would read that text as targets.

## What was cut

Per-shard toolchain profiles. Every leg installs both `base` and `gate`. A shard
profile needs an ordering model against the shared profiles (before, after,
replacing), and none was settled; without a measurement that setup time is the
bottleneck the extra schema is a guess. Add it when a measured run shows
install time dominating a leg.
