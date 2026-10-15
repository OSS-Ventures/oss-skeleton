"""The cache rules of the gate job's toolchain profiles: what turns a cache on, which a step must not.

Loaded by `.skeleton/render` from its own directory; pure functions over a
validated step, so nothing is handed over.
"""
import re
import types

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
