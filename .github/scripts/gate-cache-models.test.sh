#!/usr/bin/env bash
# Tests for the ready-to-copy gate.cache entries of docs/project-json.md (§ Restoring a
# toolchain cache in the gate, #### Ready-to-copy entries per toolchain): each
# fenced block whose info string is `json gate-cache-model` is read from the doc
# itself and run through the renderer's own validation, so a key or a path the
# renderer refuses is red here before it reaches every project.
#
# One Python process loads .skeleton/render once and calls main() in-process, as
# the rules batch of .skeleton/render.test.sh does. The bound and the admitted
# directories are read from .skeleton/render_cache.py, never re-spelled. This
# proves an entry is admissible, never that a tool uses its directory.
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT

echo "gate-cache-models"
python3 -I - "$ROOT" "$TMP" <<'PYEOF'
import contextlib, importlib.machinery, importlib.util, io, json, os, re, sys

root, tmp = sys.argv[1:3]
sys.dont_write_bytecode = True
path = os.path.join(root, ".skeleton", "render")
loader = importlib.machinery.SourceFileLoader("render", path)
render = importlib.util.module_from_spec(importlib.util.spec_from_loader("render", loader))
loader.exec_module(render)
cache_mod = render.CACHE
MAX = cache_mod.MAX_CACHE_ENTRIES
DIRS = cache_mod.CACHE_DIRS

DOC = os.path.join(root, "docs", "project-json.md")
FX = os.path.join(root, ".skeleton", "render-fixtures", "configs")
EXPECTED = [
    ("go", "go.sum", ["~/go/pkg/mod", "~/.cache/go-build"]),
    ("golangci-lint", "go.sum", ["~/.cache/golangci-lint"]),
    ("npm", "package-lock.json", ["~/.npm"]),
    ("pnpm", "pnpm-lock.yaml", ["~/.local/share/pnpm/store"]),
    ("uv", "uv.lock", ["~/.cache/uv"]),
    ("cargo", "Cargo.lock", ["~/.cargo/registry", "~/.cargo/git"]),
]
FENCE = re.compile(r"^```json gate-cache-model\n(.*?)^```$", re.M | re.S)

passed = failed = 0
def check(label, cond):
    global passed, failed
    if cond:
        print("  ok   " + label); passed += 1
    else:
        print("  FAIL " + label); failed += 1

def read_blocks(text):
    """Every block's parsed object; a block that is not one JSON object reads as a BadBlock naming it."""
    found = []
    for n, m in enumerate(FENCE.finditer(text), 1):
        try:
            found.append(json.loads(m.group(1)))
        except ValueError as exc:
            found.append(BadBlock("block %d is not one JSON object: %s" % (n, exc)))
    return found

class BadBlock(dict):
    def __init__(self, why):
        super().__init__()
        self.why = why

def accepted(label, base, group):
    """check() that a config is accepted, naming the renderer's refusal when it is not."""
    rc, err = validate(base, group)
    check(label if rc == 0 else "%s: %s" % (label, err.strip().replace("\n", " ")), rc == 0)

counter = [0]
def validate(base, entries):
    with open(os.path.join(FX, base), encoding="utf-8") as fh:
        cfg = json.load(fh)
    cfg["gate"]["cache"] = entries
    counter[0] += 1
    cfg_path = os.path.join(tmp, "case-%d.json" % counter[0])
    with open(cfg_path, "w", encoding="utf-8") as fh:
        json.dump(cfg, fh)
    err = io.StringIO()
    with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(err):
        try:
            rc = render.main(["validate", "--config", cfg_path])
        except SystemExit as exit_:
            rc = exit_.code if isinstance(exit_.code, int) else 1
    return (0 if rc is None else rc), err.getvalue()

with open(DOC, encoding="utf-8") as fh:
    entries = read_blocks(fh.read())

check("the doc holds %d gate-cache-model blocks, one JSON object each" % len(EXPECTED),
      len(entries) == len(EXPECTED) and all(isinstance(e, dict) and not isinstance(e, BadBlock) for e in entries))
for bad in (e for e in entries if isinstance(e, BadBlock)):
    check(bad.why, False)
check("each block has exactly name, paths and key",
      all(isinstance(e, dict) and sorted(e) == ["key", "name", "paths"] for e in entries))
check("the names are exactly go, golangci-lint, npm, pnpm, uv and cargo, in order",
      [e.get("name") for e in entries] == [n for n, _, _ in EXPECTED])

if len(entries) == len(EXPECTED) and all(isinstance(e, dict) and {"name", "paths", "key"} <= set(e) for e in entries):
    for entry, (name, lock, want_paths) in zip(entries, EXPECTED):
        accepted("%s alone is accepted by gate-cache.json" % name, "gate-cache.json", [entry])
        accepted("%s alone is accepted with shards" % name, "gate-cache-shards.json", [entry])
        sharded = dict(entry, key=entry["key"].replace("{os}-", "{os}-{shard}.", 1))
        check("%s has a {os}- to insert {shard}. after" % name, sharded["key"] != entry["key"])
        accepted("%s with {shard}. after {os}- is accepted with shards" % name, "gate-cache-shards.json", [sharded])
        globs = re.findall(r"\{hash:([^}]*)\}", entry["key"])
        check("%s hashes its lockfile %s" % (name, lock),
              len(globs) == 1 and globs[0].split("/")[-1] == lock)
        check("%s names only CACHE_DIRS paths" % name,
              bool(entry["paths"]) and all(p in DIRS for p in entry["paths"]))
        check("%s has exactly the paths %s" % (name, want_paths), entry["paths"] == want_paths)
    for start in range(0, len(entries), MAX):
        group = entries[start:start + MAX]
        accepted("entries %s together (at most MAX_CACHE_ENTRIES = %d) are accepted"
                 % (", ".join(e["name"] for e in group), MAX), "gate-cache.json", group)
    for field in ("name", "key"):
        values = [e[field] for e in entries]
        check("no two entries share a %s" % field, len(set(values)) == len(values))
    paths = [p for e in entries for p in e["paths"]]
    check("no two entries share a path", len(set(paths)) == len(paths))

    go = entries[0]
    rc, err = validate("gate-cache.json", [dict(go, key=go["key"] + "{date}")])
    check("the go entry with {date} appended is refused (rc 2, stderr names {date})",
          rc == 2 and "{date}" in err)
    rc, err = validate("gate-cache.json", [dict(go, paths=["node_modules"])])
    check("the go entry with paths [node_modules] is refused (rc 2)", rc == 2)

plain = "```json\n" + json.dumps({"name": "go", "paths": ["~/go/pkg/mod"], "key": "k"}) + "\n```\n"
two = read_blocks("```json gate-cache-model\n{\"a\": 1}\n{\"b\": 2}\n```\n")
check("the block reader reports two objects in one block as a bad block, not a traceback",
      len(two) == 1 and isinstance(two[0], BadBlock))
check("the block reader reads no entry from a plain json block", read_blocks(plain) == [])
check("the block reader reads an entry from a fenced gate-cache-model block",
      len(read_blocks("text\n```json gate-cache-model\n{\"name\": \"x\"}\n```\n")) == 1)
check("the block reader reads %d entries from docs/project-json.md" % len(EXPECTED), len(entries) == len(EXPECTED))
with open(os.path.join(root, "docs", "sync.md"), encoding="utf-8") as fh:
    left_behind = read_blocks(fh.read())
check("docs/sync.md holds no gate-cache-model block, they live in docs/project-json.md", len(left_behind) == 0)

print("\n%d passed, %d failed" % (passed, failed))
sys.exit(1 if failed else 0)
PYEOF
