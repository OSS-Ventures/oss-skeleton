# AGENTS.md

## Project

- **Stack**: Python 3, stdlib only
- **Entry points**: `src/app.py`
- **What CI gates**: `python3 -B -m unittest discover -s src -t src`, run by hand
- **Assumed load**: one shop, a few hundred orders a day

## Conventions

- A domain value (a status, a rate) has one owner module, and the others import it.
- A discount is data (a table keyed by customer), never a branch on one customer.
- A workaround comment names the problem it works around and the condition for its removal.
- The layering of `docs/architecture.md` holds.

## Security

- No secret in source.
