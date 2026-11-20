"""The gate job's caches: what turns one on in a toolchain profile, which a step must not, and `gate.cache`,
the one cache the renderer itself writes — restored on every run, saved only by a run of main: a push, and
with gate.skip_tested_tree its nightly run too, since a push that repeats a tested tree skips the job.

Loaded by `.skeleton/render` from its own directory, which hands over the helpers this module shares
with the rest of the schema through `bind` (a refusal's shape, the text check, the one quoting function).
The profile rules below are pure functions over a validated step and need none of them.
"""
import re
import types

_fail = _require_list = _require_object = _refuse_unknown = _check_text = _yaml_quote = None


def bind(host):
    """Take the renderer's shared helpers; called once, before `validate_gate_cache`."""
    global _fail, _require_list, _require_object, _refuse_unknown, _check_text, _yaml_quote
    _fail = host["_fail"]
    _require_list = host["_require_list"]
    _require_object = host["_require_object"]
    _refuse_unknown = host["_refuse_unknown"]
    _check_text = host["check_text"]
    _yaml_quote = host["yaml_quote"]


CACHE_WITH_KEYS = ("cache", "cache-dependency-path")
CACHE_OFF = "false"
CACHE_ACTION = "actions/cache"
# Actions known to turn a cache on with no input asking for it, each with the
# input that turns it off and the first major whose default is on (None: every
# major — setup-go's default is on from v4, and earlier majors are held too as
# a fail-safe). A known-defaults list: a bound, not proof that no other action
# caches. A tag whose major cannot be read is held to the newest default.
CACHE_ON_BY_DEFAULT = types.MappingProxyType({
    "actions/setup-go": ("cache", None),
    "actions/setup-node": ("package-manager-cache", 5),
    "astral-sh/setup-uv": ("enable-cache", None),
})
TAG_MAJOR_RE = re.compile(r"v?(\d+)")


def is_cache_action(uses):
    """`actions/cache` or one of its sub-actions, as GitHub resolves it: case-insensitively."""
    folded = uses.lower()
    return folded == CACHE_ACTION or folded.startswith(CACHE_ACTION + "/")


def cache_problem(step):
    """(field, value) of what turns a cache on in a validated step, or None.
    A `with` key is matched case-insensitively, as an action reads its inputs;
    `cache: "false"` turns a default cache off and is not one."""
    if "uses" not in step:
        return None
    if is_cache_action(step["uses"]):
        return ("uses", step["uses"])
    for key, value in step["with"]:
        if key.lower() in CACHE_WITH_KEYS and not (key.lower() == "cache" and value == CACHE_OFF):
            return ("with." + key, key)
    return None


def default_cache_problem(step):
    """(field, input) when a validated step uses an action of CACHE_ON_BY_DEFAULT
    at a major whose cache is on, and does not set that input to `"false"`."""
    if "uses" not in step:
        return None
    known = CACHE_ON_BY_DEFAULT.get(step["uses"].lower())
    if known is None:
        return None
    off_input, first_major = known
    major = TAG_MAJOR_RE.match(step["tag"])
    if first_major is not None and major and int(major.group(1)) < first_major:
        return None
    if any(key.lower() == off_input and value == CACHE_OFF for key, value in step["with"]):
        return None
    return ("uses", off_input)


# --- gate.cache ------------------------------------------------------------------
# The restore and save halves of actions/cache, pinned once here: no project chooses the action or its
# version, and `make check-actions` resolves the tag beside the SHA as for every pin. Mirrored whole by
# .github/scripts/workflows.test.sh (CACHE_SHA, CACHE_TAG).
RESTORE_ACTION = "actions/cache/restore"
SAVE_ACTION = "actions/cache/save"
CACHE_ACTION_SHA = "5a3ec84eff668545956fd18022155c47e93e2684"
CACHE_ACTION_TAG = "v4.2.3"
ENTRY_KEYS = ("name", "paths", "key")
MAX_CACHE_ENTRIES = 4
CACHE_NAME_RE = re.compile(r"[a-z0-9][a-z0-9-]{0,29}")
# The only paths a cache may hold: package managers' and compilers' own directories under the runner's
# home, never the workspace (the checkout a later step runs), never a directory of executables on PATH
# (`~/.cargo/bin`, `~/go/bin`), never a glob. Compared as exact strings.
CACHE_DIRS = (
    "~/.cache/go-build", "~/go/pkg/mod", "~/.cache/golangci-lint",
    "~/.npm", "~/.cache/yarn", "~/.local/share/pnpm/store",
    "~/.cache/pip", "~/.cache/uv",
    "~/.cargo/registry", "~/.cargo/git",
    "~/.m2/repository", "~/.gradle/caches", "~/.gradle/wrapper",
)
MAX_CACHE_KEY_LENGTH = 128
MAX_KEY_HASHES = 4
MAX_HASH_GLOB_LENGTH = 64
KEY_LITERAL_RE = re.compile(r"[A-Za-z0-9._-]")
KEY_FIRST_RE = re.compile(r"[A-Za-z0-9]")
HASH_GLOB_CHAR_RE = re.compile(r"[A-Za-z0-9._*/-]")
HASH_TOKEN = "hash:"
SHARD_TOKEN = "shard"
# The key's tokens and the expression each one renders to: nothing the pull request chooses — the runner's
# OS, the leg's shard, a hash of files in the checkout. The prefix the project writes is literal.
KEY_TOKENS = types.MappingProxyType({"os": "${{ runner.os }}", SHARD_TOKEN: "${{ matrix.shard }}"})
HASH_EXPRESSION = "${{ hashFiles('%s') }}"
TOKEN_RULE = "is not a key token: {os}, {shard} or {hash:<glob>}"
# A saved key is the prefix and this run's id, so every save is a new entry (GitHub never overwrites one)
# and a restore by the prefix alone (restore-keys) takes the newest entry main saved.
RUN_KEY_SUFFIX = "-${{ github.run_id }}"
# The key is computed once, by the restore: the save takes the restore's `cache-primary-key` output, since
# make all may create or rewrite a hashed file (a lockfile, a vendored package.json) and a second hashFiles
# would save under a prefix no restore asks for. The id is the entry's name (CACHE_NAME_RE) behind a letter.
RESTORE_STEP_ID = "restore-%s"
SAVED_KEY_EXPRESSION = "${{ steps.%s.outputs.cache-primary-key }}"
# actions/cache refuses a key longer than 512 characters, so the bound is on the key at run time, at its
# worst: each token at its longest value, the run-id suffix at a 64-bit integer's.
MAX_EXPANDED_KEY_LENGTH = 512
OS_VALUE_LENGTH = len("Windows")
HASH_VALUE_LENGTH = 64
RUN_KEY_SUFFIX_LENGTH = len("-") + 20
RESTORE_KEY_SUFFIX = "-"
# What the save adds to the make all job's condition by default: a push, which gate.yml takes on main alone;
# a push alone saves nothing when the job is skipped, see NIGHTLY_SAVE_CONDITION.
SAVE_CONDITION = " && github.event_name == 'push'"
# With gate.skip_tested_tree a push that only repeats a tested tree skips this job, so the nightly run of main
# (the one schedule gate.yml takes) saves too: any run but a pull request's.
NIGHTLY_SAVE_CONDITION = " && github.event_name != 'pull_request'"
# With release_tags a tag's run reaches the save (it is no pull request), so the save also wants a branch: an
# entry a tag saved would sit in that tag's own scope, which no other ref reads.
BRANCH_SAVE_CONDITION = " && github.ref_type == 'branch'"
DOUBLE_STAR = "**"
DOT_SEGMENTS = (".", "..")


def _hash_glob(glob, path, where):
    """A hashFiles pattern, relative to the checkout: `**` a whole segment, `*` within one, no quote."""
    def refuse(rule):
        _fail(path, where, "the glob of `{%s%s}` %s" % (HASH_TOKEN, glob, rule))
    if not glob:
        refuse("holds an empty glob")
    if len(glob) > MAX_HASH_GLOB_LENGTH:
        refuse("is longer than %d characters (MAX_HASH_GLOB_LENGTH)" % MAX_HASH_GLOB_LENGTH)
    bad = next((char for char in glob if not HASH_GLOB_CHAR_RE.fullmatch(char)), None)
    if bad is not None:
        refuse("`%s` is refused: a glob holds only letters, digits, `.`, `_`, `-`, `*` and `/`" % bad)
    if glob.startswith("/"):
        refuse("is absolute: hashFiles reads the checkout")
    segments = glob.split("/")
    if "" in segments:
        refuse("holds an empty segment (`//` or a trailing `/`)")
    if any(segment in DOT_SEGMENTS for segment in segments):
        refuse("holds a `.` or `..` segment")
    if any(DOUBLE_STAR in segment and segment != DOUBLE_STAR for segment in segments):
        refuse("`**` stands alone as a whole segment")
    return HASH_EXPRESSION % glob


def _expand_token(token, path, where, sharded):
    if token.startswith(HASH_TOKEN):
        return _hash_glob(token[len(HASH_TOKEN):], path, where)
    if token not in KEY_TOKENS:
        _fail(path, where, "`{%s}` %s" % (token, TOKEN_RULE))
    if token == SHARD_TOKEN and not sharded:
        _fail(path, where, "`{shard}` needs `shards`: without them the make all job is one job, with no matrix.shard")
    return KEY_TOKENS[token]


def _token_value_length(token, shard_name_length):
    """The longest value a validated token takes at run time."""
    if token.startswith(HASH_TOKEN):
        return HASH_VALUE_LENGTH
    return shard_name_length if token == SHARD_TOKEN else OS_VALUE_LENGTH


def expand_key(key, path, where, sharded, shard_name_length):
    """The key's prefix as gate.yml writes it: literal [A-Za-z0-9._-], each token its expression. Refused when
    its worst case at run time, `shard_name_length` the longest a shard's name may be, passes what
    actions/cache accepts."""
    _check_text(key, path, where, allow_empty=False)
    if len(key) > MAX_CACHE_KEY_LENGTH:
        _fail(path, where, "is longer than %d characters (MAX_CACHE_KEY_LENGTH)" % MAX_CACHE_KEY_LENGTH)
    if not KEY_FIRST_RE.fullmatch(key[0]):
        _fail(path, where, "must open with a letter or digit: the key's prefix is the project's own")
    out, hashes, worst, i = [], 0, RUN_KEY_SUFFIX_LENGTH, 0
    while i < len(key):
        char = key[i]
        if char == "{":
            end = key.find("}", i)
            if end < 0:
                _fail(path, where, "an unclosed `{`: a token is {os}, {shard} or {hash:<glob>}")
            token = key[i + 1:end]
            hashes += token.startswith(HASH_TOKEN)
            out.append(_expand_token(token, path, where, sharded))
            worst += _token_value_length(token, shard_name_length)
            i = end + 1
            continue
        if not KEY_LITERAL_RE.fullmatch(char):
            _fail(path, where, "`%s` is refused: a key holds letters, digits, `.`, `_`, `-` and the tokens {os}, "
                               "{shard} and {hash:<glob>}" % (char if char != " " else "' '"))
        out.append(char)
        worst += 1
        i += 1
    if hashes > MAX_KEY_HASHES:
        _fail(path, where, "holds %d {hash:<glob>} tokens, more than the %d a key may (MAX_KEY_HASHES)" % (hashes, MAX_KEY_HASHES))
    if worst > MAX_EXPANDED_KEY_LENGTH:
        _fail(path, where, "expands to at most %d characters at run time, more than the %d actions/cache accepts "
                           "(MAX_EXPANDED_KEY_LENGTH: each {shard} at %d, each {hash:<glob>} at %d, the run id at %d)"
              % (worst, MAX_EXPANDED_KEY_LENGTH, shard_name_length, HASH_VALUE_LENGTH, RUN_KEY_SUFFIX_LENGTH))
    return "".join(out)


def _validate_paths(paths, path, where, taken):
    """One entry's paths, each of CACHE_DIRS and listed once across every entry; `taken` maps each to its place."""
    _require_list(paths, path, where)
    if not paths:
        _fail(path, where, "must hold at least one path")
    for i, value in enumerate(paths):
        here = "%s[%d]" % (where, i)
        if not isinstance(value, str):
            _fail(path, here, "must be a string")
        if value not in CACHE_DIRS:
            _fail(path, here, "`%s` is not a cache directory the gate may restore: one of %s, never the "
                              "workspace, a directory on PATH or a glob" % (value, ", ".join(CACHE_DIRS)))
        if value in taken:
            _fail(path, here, "`%s` is already listed at %s" % (value, taken[value]))
        taken[value] = here
    return tuple(paths)


def _validate_name(name, path, where, names):
    if not isinstance(name, str):
        _fail(path, where, "must be a string")
    if not CACHE_NAME_RE.fullmatch(name):
        _fail(path, where, "%r must match [a-z0-9][a-z0-9-]{0,29}" % name)
    if name in names:
        _fail(path, where, "`%s` is already the name of %s" % (name, names[name]))
    return name


def validate_gate_cache(entries, path, where, sharded, shard_name_length):
    """gate.cache: at most MAX_CACHE_ENTRIES `{name, paths, key}`, absent or [] meaning none. Returns
    ({"name", "paths", "prefix"}, ...), the prefix the key's expansion (expand_key); `shard_name_length` is
    the longest a shard's name may be (render_gate.py's MAX_SHARD_NAME_LENGTH)."""
    _require_list(entries, path, where)
    if len(entries) > MAX_CACHE_ENTRIES:
        _fail(path, where, "holds %d entries, more than the %d a gate may restore (MAX_CACHE_ENTRIES)"
              % (len(entries), MAX_CACHE_ENTRIES))
    names, keys, taken, result = {}, {}, {}, []
    for i, entry in enumerate(entries):
        here = "%s[%d]" % (where, i)
        _require_object(entry, path, here)
        _refuse_unknown(entry, ENTRY_KEYS, path, here)
        for key in ENTRY_KEYS:
            if key not in entry:
                _fail(path, here, "`%s` is required" % key)
        name = _validate_name(entry["name"], path, here + ".name", names)
        names[name] = here
        paths = _validate_paths(entry["paths"], path, here + ".paths", taken)
        prefix = expand_key(entry["key"], path, here + ".key", sharded, shard_name_length)
        if entry["key"] in keys:
            _fail(path, here + ".key", "`%s` is already the key of %s" % (entry["key"], keys[entry["key"]]))
        keys[entry["key"]] = here
        result.append(types.MappingProxyType({"name": name, "paths": paths, "prefix": prefix}))
    return tuple(result)


def _cache_step(verb, action, entry, condition, restore):
    """A restore computes the key and carries the id its save reads it back through."""
    step_id = RESTORE_STEP_ID % entry["name"]
    key = entry["prefix"] + RUN_KEY_SUFFIX if restore else SAVED_KEY_EXPRESSION % step_id
    lines = ["- name: " + _yaml_quote("%s the %s cache" % (verb, entry["name"]))]
    if restore:
        lines.append("  id: " + step_id)
    lines += ["  if: " + _yaml_quote(condition),
              "  uses: %s@%s # %s" % (action, CACHE_ACTION_SHA, CACHE_ACTION_TAG),
              "  with:",
              "    key: " + _yaml_quote(key),
              "    path: |"]
    lines.extend("      " + value for value in entry["paths"])
    if restore:
        lines.append("    restore-keys: " + _yaml_quote(entry["prefix"] + RESTORE_KEY_SUFFIX))
    return lines


def cache_restore_lines(entries, condition, nightly=False, pushless=False):
    """After the readiness step (and the skip_paths decision), before the toolchain: one restore per entry,
    under the make all job's condition. No `fail-on-cache-miss`: a miss runs the gate cold. `pushless`
    (release_tags.skip_default_branch_push): this workflow saves none."""
    if not entries:
        return ()
    who = "a push to main or its nightly run" if nightly else "a push to main"
    lines = ["# gate.cache (.skeleton/project.json, docs/project-json.md § Restoring a toolchain cache in the gate):",
             "# each cache is restored here, on every run, from the newest entry main saved;"]
    if pushless:
        lines += ["# this workflow saves none (release_tags.skip_default_branch_push: no push of main runs it), so only a",
                  "# workflow of this project that saves on main under the same key prefix and paths fills it."]
    else:
        lines.append("# only %s saves one, after this job's own run passed (the steps at the end)." % who)
    for entry in entries:
        lines += _cache_step("Restore", RESTORE_ACTION, entry, condition, restore=True)
    return tuple(lines)


def cache_save_lines(entries, condition, nightly=False, branch_only=False, pushless=False):
    """After the job's last run: one save per entry, on a push alone (or, `nightly`, on the nightly run of main
    too), and only when every step before it in this job succeeded (an `if` holding no status function is
    `success() &&` it). With shards, `fail-fast: false` leaves the other legs running: a leg saves on its own
    success, whatever another leg does. `branch_only` (release_tags) adds a branch term, a tag's run saving none;
    `pushless` (release_tags.skip_default_branch_push) renders none, no run of the workflow reaching a push of main."""
    if not entries or pushless:
        return ()
    who = "a push to main or its nightly run" if nightly else "a push to main alone"
    lines = ["# gate.cache: saved by %s, after this job's own run passed (with" % who,
             "# shards, this leg's alone: another leg may still fail), under the key its restore",
             "# computed; a pull request's run reaches no save step."]
    save = NIGHTLY_SAVE_CONDITION if nightly else SAVE_CONDITION
    if branch_only:
        lines.append("# With release_tags a tag's run never saves: an entry saved there would sit in that tag's own scope.")
        save += BRANCH_SAVE_CONDITION
    for entry in entries:
        lines += _cache_step("Save", SAVE_ACTION, entry, condition + save, restore=False)
    return tuple(lines)
