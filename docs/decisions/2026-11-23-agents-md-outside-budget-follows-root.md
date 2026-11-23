# The outside budget is the root budget minus the block's

`docs-check` held the root `AGENTS.md` to `ROOT_MAX` 32768, the skeleton block
to `BLOCK_MAX` 22000 and the bytes outside the markers to a third literal,
`OUTSIDE_MAX` 8000. Block plus outside came to 30000, so 2768 bytes of the root
file were reserved for nobody, and a project whose § Project was 8228 bytes,
with the whole file well under the root budget, failed `make harness` over a
number nothing justified.

## What was decided

- **`OUTSIDE_MAX` is `ROOT_MAX - BLOCK_MAX`**, 10768 at today's values: a block at
  its budget leaves exactly the outside budget, and the sum can no longer
  exceed the root budget unnoticed.
- **One owner of the subtraction for the sync**: `.skeleton/render_docs.py`
  (`DEFAULT_OUTSIDE_MAX`), which already owns the cap reading and the defaults
  `docs-check` and the sync read through `--limits`. `docs-check` spells the
  same expression over its own literals for the case where the reader fails;
  `render.test.sh` pins the three literals equal and the two differences equal.
- **The sync asks the owner, never a sed.** It read the ceilings off `docs-check`
  by matching `^OUTSIDE_MAX=[0-9]`; once the constant is an expression that
  match finds nothing and the budget lines disappear without a word. It now
  calls `render_docs.py --defaults`, and says so when that does not answer.
- **A `docs_check` derogation under the new default is invalid**: `outside_max`
  from 8000 to 10767 is refused by the floor the reader already enforces
  (a derogation raises, never lowers). No known project holds a block.

## Alternatives rejected

- Raising the literal to 10768: two numbers to keep in step by hand, the drift
  this removes.
- Reading the expression out of `docs-check` in the sync: a parser of shell
  arithmetic in the sync, for a number the Python reader already holds.
