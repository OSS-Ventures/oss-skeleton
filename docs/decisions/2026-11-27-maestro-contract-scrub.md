# Maestro contract scrub: no private reference, one profile value removed

The skeleton goes public in place. Its code, comments, refusal messages and
vendored Maestro contract no longer cite Maestro's private repository, and the
vendored contract no longer carries the one downstream project name it held.

## What changed

- **The `previews` refusals.** The `preview` block (`RETIRED_TOP_KEYS` in
  `.skeleton/render`) and the `previews` answer (`RETIRED_MODULES` in
  `.skeleton/render_features.py`, English and French) now say the module moved
  to Maestro and point at `docs/decisions/2026-11-25-previews-removed.md`. They
  carry no repository slug and no issue number.
- **Four comments** lost their private reference and keep their sentence: the
  recap grammar in `.github/scripts/recap.py`, the port note in
  `.github/scripts/tested-tree`, the docstring of `nameable` in
  `.github/agent-migration-check`, and the loader comment in
  `.github/scripts/maestro-config-check-verify.test.sh`.
- **The profile value** that named a downstream project is gone from the
  vendored enum, so `prompt_profile` accepts empty, `generic` and null. Both
  schema descriptions (the property and rule 20) and the fixture reason follow.
- **A second deliberate exception** is stated in the schema's opening
  description: an explicit value naming Maestro's default layout is accepted by
  Maestro and refused here; leaving the key empty selects the same layout.
- **A test pins the enum** instead of naming the value, so a re-vendor that
  brings it back fails.

`.skeleton/maestro/SOURCE` is not touched: it still names the upstream commit
the rest of the contract was vendored from.

## The cost

A project whose `.maestro.yml` sets the removed value explicitly is refused by
`make harness` after its next sync. The fix is to leave the key empty, which
Maestro reads as the same layout.

## For Maestro's owner

Rename the profile upstream. Until then, a re-vendor of the contract brings the
value back. The enum pin fails that re-vendor, but the two descriptions and the
fixture reason would come back with no check catching them.

## Not in this change

`docs/maestro.md`, `docs/agent-loop.md`, `docs/sync.md`, both `.maestro.yml`
copies and `docs/decisions/2026-11-25-previews-removed.md` also carry private
references; the Maestro doc removal epic owns them. Until it lands,
`docs/sync.md` still quotes the old wording of the refusal.
