# An org can be accepted as unverifiable for action pins, per project

The action-pin check compares each pinned SHA with the tag its comment names.
Under `--require-resolution`, which CI runs, a lookup GitHub refuses fails, so an
unverified pin never passes there. One downstream project pins actions from an
org whose IP allow list answers GitHub-hosted runners with 403: CI can never
compare those pins, and the project's gate stayed red.

## What was decided

The owner accepted that org as unverifiable for that project. A project lists such
orgs in `.skeleton/project.json` `action_pins.accepted_unverifiable`, each with who
accepted it, when, and why. Under `--require-resolution`, a plain 403 on a listed
org's lookup then warns, naming the acceptance, instead of failing.

Everything else stays strict: the listed org's 401, 5xx, network failure, missing
tag, invalid answer and rate limit still fail, `--fix` still fails, and every org
that is not listed is unchanged.

## Why this shape

- **Per project, not in the skeleton.** Which org a project trusts unverified is
  that project's risk to take; the skeleton ships no entry.
- **Only a plain 403.** That is the refusal an IP allow list produces. A rate limit
  is anyone's to cause, so it never qualifies; a 5xx or a network failure is
  transient, and a rerun settles it.
- **One reader.** `.skeleton/render_pins.py` validates and reads the block for both
  the renderer and the check, with the renderer's strict JSON reading; the check
  enforces the schema version itself, since the CI job that runs it renders nothing.

## What it costs

The acceptance is org-wide and open-ended: every present and future repository and
tag of that org, with no expiry. An impostor SHA from that org's fork network is not
compared in CI. `accepted_by` is an assertion; the reviewed commit that adds the
entry is the evidence.

An earlier version made any refusal warn in CI, for every org; a review after the
cycle cap showed that left any blocked org's pins unverified, and it was reverted
before it landed. Accepting an org is now an explicit, named, per-project decision.
