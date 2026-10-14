# Lots

What `make lot` does around a worktree, and how a project hangs its own
isolation — a database, a port pair — on it. AGENTS.md pipeline step 1 is the
rule; this is the reference. The launcher is `.claude/bin/lot`.

## The hook contract

`LOT_HOOK_CREATE` runs once the worktree exists, `LOT_HOOK_REMOVE` before it
goes. Each is a shell command run through `sh -c`, and:

- **It runs from the main repo root**, not the worktree. A hook that touches
  anything worktree-local — a migration, an install — must `cd "$LOT_DIR"`
  first.
- **Four variables are exported**: `LOT_NAME`, `LOT_N`, `LOT_PORT_OFFSET`
  (always equal to `LOT_N`) and `LOT_DIR`, the worktree's absolute path.
- **The lot env file is written before the create hook runs**, so the hook
  appends to it rather than creating it.
- **A failed create hook leaves the worktree behind**, and says so. The remove
  hook must therefore tolerate whatever half the create hook got through.
- **The remove hook runs while the worktree still exists**, and a failure of it
  removes nothing: fix the hook and run `make lot-remove` again.

## The lot env file

`.env.lot` in the worktree carries `LOT_NAME`, `LOT_N` and `LOT_PORT_OFFSET`
and is where a create hook appends the lot's own values. `make lot` refuses to
start unless the repository's `.gitignore` ignores it.

**The project's env loader must read it**, after or instead of `.env`. A loader
that never opens `.env.lot` never sees the lot's database or ports, and the app
silently binds its defaults — the failure `make lot` exists to prevent. A hook
that needs a value itself — a migration run — passes it explicitly and never
relies on the loader.

## Stripped keys

`make lot` copies the **gitignored** env files into the worktree and drops the
keys in `LOT_ENV_STRIP` from those copies (default `PORT DATABASE_URL`). Env
loaders are commonly first-wins, so a value appended after an inherited one is
dead: **once stripped from the copies, a key's only occurrence among the
gitignored env files is the line the hook writes to `.env.lot`.** Two limits:

- A key the hook sets but `LOT_ENV_STRIP` does not name is not stripped, and
  the inherited value wins under a first-wins loader. Name every key the hook
  writes.
- **A tracked env file is never stripped**: it arrives with the checkout, and
  the copy step skips anything git does not ignore.

## A database per lot

A Postgres database per lot, as one script the hooks point at. `make lot`
reads the three variables from its environment, so in the project's `Makefile`
they are exported, with no quotes around the values:

```make
export LOT_ENV_STRIP   = PORT DATABASE_URL WEB_PORT API_PROXY_TARGET
export LOT_HOOK_CREATE = sh scripts/lot-db.sh create
export LOT_HOOK_REMOVE = sh scripts/lot-db.sh remove
```

A name left unexported never reaches `make lot`, which then falls back to its
default strip list — silently — and runs no hook.

```sh
#!/bin/sh
# scripts/lot-db.sh — a database and a port pair per lot
set -eu
PSQL="psql -X -v ON_ERROR_STOP=1 -h localhost -U postgres -d postgres"
PREFIX="app_lot_"
MAX_IDENT=63                                  # Postgres truncates silently past this
DB="$PREFIX$LOT_NAME"                         # unmapped: auth-api and auth_api stay two
TEMPLATE="app_template"                       # outside app_lot_, so no lot name can reach it
API_PORT=$((8080 + LOT_PORT_OFFSET))          # one offset, one place
WEB_PORT=$((4200 + LOT_PORT_OFFSET))

# LOT_NAME is [a-z0-9_-], validated by .claude/bin/lot, so a quoted
# identifier is safe and keeps the name exactly as given.
case "$1" in
create)
  if [ "${#DB}" -gt "$MAX_IDENT" ]; then
    echo "lot name too long: $DB exceeds $MAX_IDENT bytes" >&2
    exit 1
  fi
  $PSQL -c "CREATE DATABASE \"$DB\" TEMPLATE \"$TEMPLATE\";"
  url="postgres://postgres@localhost:5432/$DB"
  {
    printf 'DATABASE_URL=%s\n' "$url"
    printf 'PORT=%s\nWEB_PORT=%s\nAPI_PROXY_TARGET=http://localhost:%s\n' \
      "$API_PORT" "$WEB_PORT" "$API_PORT"
  } >>"$LOT_DIR/.env.lot"
  # The clone carries the template's migration level, not the base's. The URL
  # is passed explicitly: this hook never relies on the env loader.
  (cd "$LOT_DIR" && DATABASE_URL="$url" make migrate)
  ;;
remove)
  # A name over the limit was refused at create, so no such database exists.
  [ "${#DB}" -le "$MAX_IDENT" ] || exit 0
  $PSQL -c "DROP DATABASE IF EXISTS \"$DB\";"   # absent when create failed early
  ;;
*)
  echo "usage: $0 create|remove" >&2
  exit 2
  ;;
esac
```

**`CREATE DATABASE … TEMPLATE` fails while anything is connected to the
template**, and a dev server is always connected to the database it serves. Use
a dedicated template database nobody connects to — `app_template` above,
refreshed from the dev database by a make target when the schema moves — or
stop the dev server before `make lot`.

**Why the name is not mapped.** Folding `-` to `_` makes `auth-api` and
`auth_api` one database, and removing either lot would drop the other's. The
name keeps its characters inside a quoted identifier instead, and a name whose
identifier exceeds Postgres's 63-byte limit is refused, since Postgres would
truncate it and two long names could then collide.

The web port and the proxy target it points at come from one offset in one
place: set separately, they drift apart, and the lot's front end quietly talks
to another lot's API. Names, ports, the template database and the migrate
command are the project's; the shape is what carries over. `LOT_NAME` reaches
`psql` inside a statement, which is why `.claude/bin/lot` validates it as
`[a-z0-9_-]` before any hook runs.
