"""The feature catalogue, .skeleton/catalogue.json, and the optional `features` block of project.json.

    "features": {"<slug>": {"on": true|false, "rev": <n>}, ...}

An absent block means every module is on; an empty one is refused. A module the
block does not name is unanswered: new for the sync's questions, off wherever the
selection is read. `on` is a boolean; `rev` is the catalogue `rev` the answer was
given at, an integer of at least 1 and never ahead of the catalogue's. Every
answered on module's answered `requires` are on. A `rev` behind the catalogue's is valid — that module is
pending, and asking it again is the sync's business, not a schema error. An
unknown key is refused at every level. Schema v3 only.

The one owner of these rules. `.skeleton/render` loads this module from its own
directory and hands over its shared helpers through `bind`, then calls
`validate_features` on the block, which raises the first problem the way the
rest of the schema does. `.skeleton/features`, the CLI every other script reads
the selection through, calls the functions below and prints every problem, in
French and in English.

The catalogue, `{"version": 1, "modules": {slug: {...}}}`, in the order the
modules are asked. Each module holds MODULE_KEYS and nothing else:

- `rev`, `meaning` — `rev` is bumped by hand when a module's meaning changes,
  and every project is asked about it again; `meaning` is the sha256 of the
  module's `features describe` projection, so any change to it forces that
  decision (`features meaning`).
- the card, in French — CARD_KEYS; `recommande` is a boolean and `default`
  equals it. The dependency sentence is generated from `requires`, never stored.
- `requires` (slugs), `maestro` (MAESTRO_VALUES), `rules` (ledger ids of
  .skeleton/rules.tsv), `files` and `active` (patterns: a trailing `/` is a
  prefix, anything else an fnmatch over the whole path; `active` is the subset
  withheld when the module is off; the optional `needed_by` maps one of those paths to the
  modules whose being on keeps it shipped), `prefill` (`strong` and `weak` signal lists,
  PREFILL_KINDS).
"""
import collections
import fnmatch
import json
import os
import re

BLOCK = "features"
CORE = "core"
CATALOGUE_FILE = "catalogue.json"
CATALOGUE_VERSION = 1
CARD_KEYS = ("name_fr", "accroche", "c_est_quoi", "installe", "exemple", "quotidien", "si_non", "cout", "benefice")
MODULE_KEYS = ("rev", "meaning") + CARD_KEYS + ("recommande", "recommande_pourquoi", "default", "requires",
                                                "maestro", "rules", "files", "active", "prefill")
MAESTRO_VALUES = ("yes", "part", "no")
OPTIONAL_MODULE_KEYS = ("needed_by",)
ENTRY_KEYS = ("on", "rev")
# Modules the catalogue once held, refused by name with the hand edit: (English, French).
RETIRED_MODULES = {
    "previews": ("the `previews` module is gone (it moved to Maestro): delete the "
                 "`previews` answer from `features`, and the `preview` block from .skeleton/project.json if it holds "
                 "one; nothing else changes (oss-skeleton docs/decisions/2026-11-25-previews-removed.md)",
                 "le module « previews » n'existe plus (il passe chez Maestro) : "
                 "supprimez la réponse « previews » de `features`, et le bloc `preview` de .skeleton/project.json "
                 "s'il y en a un ; rien d'autre ne change (oss-skeleton docs/decisions/2026-11-25-previews-removed.md)"),
}
SLUG_RE = re.compile(r"[a-z][a-z0-9-]{0,29}")
MEANING_RE = re.compile(r"[0-9a-f]{64}")
# Each signal kind, and the keys a signal of that kind holds beside `kind` and `signal_fr`.
PREFILL_KINDS = {
    "path": ("path",),
    "settings-hook": ("commands",),
    "maestro-filled": (),
    "tracked-glob": ("glob", "exclude"),
    "json-key": ("file", "key"),
    "agents-heading": ("heading",),
}
PREFILL_STRENGTHS = ("strong", "weak")
SIGNAL_LIST_KEYS = ("commands", "exclude")

Problem = collections.namedtuple("Problem", "where en fr")

_fail = None


def bind(host):
    """Take the renderer's `_fail`; called once by `.skeleton/render`."""
    global _fail
    _fail = host["_fail"]


class CatalogueError(Exception):
    """The catalogue itself is broken: a defect of the skeleton, never of the project."""


# --- the catalogue ----------------------------------------------------------------

def default_catalogue_path():
    return os.path.join(os.path.dirname(os.path.abspath(__file__)), CATALOGUE_FILE)


def _is_int(value):
    return type(value) is int


def _string_list(value):
    return isinstance(value, list) and all(isinstance(item, str) and item for item in value)


def _signal_problems(slug, strength, signal):
    where = "%s.prefill.%s" % (slug, strength)
    if not isinstance(signal, dict) or signal.get("kind") not in PREFILL_KINDS:
        return ["%s: a signal is an object whose `kind` is one of %s" % (where, ", ".join(PREFILL_KINDS))]
    allowed = ("kind", "signal_fr") + PREFILL_KINDS[signal["kind"]]
    problems = ["%s: unknown key `%s` in a %s signal" % (where, key, signal["kind"]) for key in signal if key not in allowed]
    problems += ["%s: `%s` is required in a %s signal" % (where, key, signal["kind"]) for key in allowed if key not in signal]
    if problems:
        return problems
    # A probe reads these as they are: a wrong type would crash `questions` or
    # match wrongly (a string `commands` iterated character by character).
    for key in allowed[1:]:
        ok = _string_list(signal[key]) if key in SIGNAL_LIST_KEYS else isinstance(signal[key], str) and signal[key]
        # The probe reads `commands` with all(): an empty list holds everywhere.
        ok = ok and (key != "commands" or signal[key])
        if not ok:
            want = ("a non-empty list of non-empty strings" if key == "commands"
                    else "a list of non-empty strings" if key in SIGNAL_LIST_KEYS else "a non-empty string")
            problems.append("%s: `%s` must be %s" % (where, key, want))
    return problems


def _needed_by_problems(slug, module, slugs):
    """`needed_by` maps a path of the module's own `active` list to the other modules that read it."""
    needed = module.get("needed_by", {})
    if not isinstance(needed, dict):
        return ["%s.needed_by: must be an object of reader lists" % slug]
    problems = []
    for path, readers in needed.items():
        if not isinstance(module["active"], list) or path not in module["active"]:
            problems.append("%s.needed_by: `%s` is not in the module's own active list" % (slug, path))
        if not _string_list(readers) or not readers:
            problems.append("%s.needed_by.%s: must be a non-empty list of module slugs" % (slug, path))
            continue
        problems += ["%s.needed_by.%s: `%s` is not another module" % (slug, path, reader)
                     for reader in readers if reader not in slugs or reader == slug]
    return problems


def _module_problems(slug, module, slugs):
    if not SLUG_RE.fullmatch(slug) or slug == CORE:
        return ["%r is not a module slug: [a-z][a-z0-9-]{0,29}, never `core`" % slug]
    if not isinstance(module, dict):
        return ["%s: must be an object" % slug]
    problems = ["%s: unknown key `%s`" % (slug, key) for key in module if key not in MODULE_KEYS + OPTIONAL_MODULE_KEYS]
    problems += ["%s: `%s` is required" % (slug, key) for key in MODULE_KEYS if key not in module]
    if problems:
        return problems
    if not _is_int(module["rev"]) or module["rev"] < 1:
        problems.append("%s.rev: must be an integer of at least 1" % slug)
    if not isinstance(module["meaning"], str) or not MEANING_RE.fullmatch(module["meaning"]):
        problems.append("%s.meaning: must be 64 lowercase hex characters" % slug)
    for key in CARD_KEYS:
        if not isinstance(module[key], str) or not module[key].strip():
            problems.append("%s.%s: must be a non-empty string" % (slug, key))
    if not isinstance(module["recommande_pourquoi"], str):
        problems.append("%s.recommande_pourquoi: must be a string" % slug)
    if type(module["recommande"]) is not bool or module["default"] is not module["recommande"]:
        problems.append("%s: `recommande` is a boolean and `default` equals it" % slug)
    if module["maestro"] not in MAESTRO_VALUES:
        problems.append("%s.maestro: must be one of %s" % (slug, ", ".join(MAESTRO_VALUES)))
    for key in ("requires", "rules", "files", "active"):
        if not isinstance(module[key], list) or (module[key] and not _string_list(module[key])):
            problems.append("%s.%s: must be a list of non-empty strings" % (slug, key))
    if not problems:
        problems += ["%s.requires: `%s` is not a module" % (slug, dep) for dep in module["requires"]
                     if dep not in slugs or dep == slug]
    problems += _needed_by_problems(slug, module, slugs)
    prefill = module["prefill"]
    if not isinstance(prefill, dict) or set(prefill) - set(PREFILL_STRENGTHS):
        problems.append("%s.prefill: must be an object of %s signal lists" % (slug, " and ".join(PREFILL_STRENGTHS)))
    else:
        for strength, signals in prefill.items():
            if not isinstance(signals, list):
                problems.append("%s.prefill.%s: must be a list" % (slug, strength))
                continue
            for signal in signals:
                problems += _signal_problems(slug, strength, signal)
    return problems


def _cycle(modules):
    """A module that reaches itself through `requires`, or None."""
    state = {}

    def visit(slug):
        state[slug] = "open"
        for dep in modules[slug]["requires"]:
            if state.get(dep) == "open" or (dep not in state and visit(dep)):
                return True
        state[slug] = "done"
        return False

    for slug in modules:
        if slug not in state and visit(slug):
            return slug
    return None


def catalogue_problems(data):
    """Every way `data` is not a catalogue, as English sentences; [] when it is one."""
    if not isinstance(data, dict) or set(data) != {"version", "modules"}:
        return ["(top level): must be {\"version\": %d, \"modules\": {...}}" % CATALOGUE_VERSION]
    if not _is_int(data["version"]) or data["version"] != CATALOGUE_VERSION:
        return ["version: must be the integer %d" % CATALOGUE_VERSION]
    modules = data["modules"]
    if not isinstance(modules, dict) or not modules:
        return ["modules: must be a non-empty object"]
    problems = []
    for slug, module in modules.items():
        problems += _module_problems(slug, module, modules)
    if not problems:
        looped = _cycle(modules)
        if looped:
            problems.append("%s.requires: the dependencies loop back to `%s`" % (looped, looped))
    return problems


def _object_without_duplicates(pairs):
    seen = {}
    for key, value in pairs:
        if key in seen:
            raise ValueError("duplicate key `%s`" % key)
        seen[key] = value
    return seen


def load_catalogue(path=None):
    """The catalogue at `path` (default: beside this file), validated. Raises CatalogueError."""
    path = path or default_catalogue_path()
    try:
        with open(path, encoding="utf-8") as handle:
            data = json.load(handle, object_pairs_hook=_object_without_duplicates)
    except OSError as err:
        raise CatalogueError("%s: cannot read: %s" % (path, err.strerror))
    except ValueError as err:
        raise CatalogueError("%s: invalid JSON: %s" % (path, err))
    problems = catalogue_problems(data)
    if problems:
        raise CatalogueError("%s: %s" % (path, "; ".join(problems)))
    return data


def slugs(catalogue):
    return list(catalogue["modules"])


# --- the `features` block -----------------------------------------------------------

def _q(slug):
    return "« %s »" % slug


def _entry_problems(slug, entry, catalogue):
    where = "%s.%s" % (BLOCK, slug)
    if not isinstance(entry, dict):
        return [Problem(where, "must be an object {\"on\": true|false, \"rev\": <n>}",
                        "doit être un objet {\"on\": true|false, \"rev\": <n>}")]
    problems = [Problem(where, "unknown key `%s`" % key, "clé inconnue « %s »" % key)
                for key in sorted(entry) if key not in ENTRY_KEYS]
    problems += [Problem(where, "`%s` is required" % key, "« %s » est obligatoire" % key)
                 for key in ENTRY_KEYS if key not in entry]
    if "on" in entry and type(entry["on"]) is not bool:
        problems.append(Problem(where + ".on", "must be true or false", "doit valoir true ou false"))
    if "rev" in entry:
        rev, ahead = entry["rev"], catalogue["modules"][slug]["rev"]
        if not _is_int(rev) or rev < 1:
            problems.append(Problem(where + ".rev", "must be an integer of at least 1",
                                    "doit être un entier d'au moins 1"))
        elif rev > ahead:
            problems.append(Problem(
                where + ".rev",
                "rev %d is ahead of the catalogue's %d: a newer skeleton wrote this file; sync from it" % (rev, ahead),
                "la rev %d est en avance sur celle du catalogue (%d) : un squelette plus récent a écrit ce "
                "fichier ; synchronisez depuis celui-ci" % (rev, ahead)))
    return problems


def shape_problems(block, catalogue):
    if not isinstance(block, dict):
        return [Problem(BLOCK, "must be an object of modules, or absent",
                        "doit être un objet de modules, ou absent")]
    problems = []
    for slug in block:
        if slug == CORE:
            problems.append(Problem("%s.%s" % (BLOCK, slug), "`core` is never a choice: it is always on",
                                    "« core » n'est jamais un choix : il est toujours actif"))
        elif slug in RETIRED_MODULES:
            problems.append(Problem("%s.%s" % (BLOCK, slug), "retired module `%s`: %s" % (slug, RETIRED_MODULES[slug][0]),
                                    "module retiré %s : %s" % (_q(slug), RETIRED_MODULES[slug][1])))
        elif slug not in catalogue["modules"]:
            problems.append(Problem("%s.%s" % (BLOCK, slug), "unknown module `%s`: not in the catalogue" % slug,
                                    "module inconnu %s : absent du catalogue" % _q(slug)))
        else:
            problems += _entry_problems(slug, block[slug], catalogue)
    return problems


def dependency_problems(on, catalogue):
    """One problem per on module whose required module is off; `on` maps the answered slugs to a bool.

    A module the block does not name is unanswered: it is neither checked nor checked against.
    """
    problems = []
    for slug, module in catalogue["modules"].items():
        if not on.get(slug):
            continue
        for dep in module["requires"]:
            if on.get(dep) is False:
                problems.append(Problem(
                    "%s.%s" % (BLOCK, slug),
                    "`%s` requires `%s`, which is off: turn `%s` on or `%s` off" % (slug, dep, dep, slug),
                    "%s nécessite %s, désactivé : activez %s ou désactivez %s." % (_q(slug), _q(dep), dep, slug)))
    return problems


def block_problems(block, catalogue):
    """Every problem of a `features` block (None when absent), shape first; [] when it is valid."""
    if block is None:
        return []
    problems = shape_problems(block, catalogue)
    if problems:
        return problems
    if not block:
        return [Problem(BLOCK, "names no module: list the answered modules, or drop the block (absent means every module on)",
                        "ne nomme aucun module : listez les modules répondus, ou retirez le bloc (absent veut dire tous actifs)")]
    on = {slug: entry["on"] for slug, entry in block.items()}
    return dependency_problems(on, catalogue)


# A module the block does not name has no answer yet; it reads off until a sync asks and records it.
UNANSWERED_ON = False


def selection(block, catalogue):
    """{slug: on} in catalogue order, for a block that validated; absent means every module on."""
    if block is None:
        return {slug: True for slug in catalogue["modules"]}
    return {slug: block[slug]["on"] if slug in block else UNANSWERED_ON for slug in catalogue["modules"]}


STATUS_NEW, STATUS_CHANGED, STATUS_SAME = "nouveau", "sens changé", "inchangé"


def status(block, slug, catalogue):
    """nouveau: no stored answer; sens changé: answered at an older rev; inchangé otherwise."""
    entry = (block or {}).get(slug)
    if not isinstance(entry, dict) or not _is_int(entry.get("rev")):
        return STATUS_NEW
    return STATUS_CHANGED if entry["rev"] < catalogue["modules"][slug]["rev"] else STATUS_SAME


def answers_problems(answers, catalogue):
    """An answers file is {slug: true|false} over every module of the catalogue, and nothing else."""
    if not isinstance(answers, dict):
        return [Problem("(answers)", "must be an object {\"<module>\": true|false, ...}",
                        "doit être un objet {\"<module>\": true|false, ...}")]
    problems = []
    for slug, value in answers.items():
        where = "(answers).%s" % slug
        if slug == CORE:
            problems.append(Problem(where, "`core` is never a choice: it is always on",
                                    "« core » n'est jamais un choix : il est toujours actif"))
        elif slug in RETIRED_MODULES:
            problems.append(Problem(where, "retired module `%s`: %s" % (slug, RETIRED_MODULES[slug][0]),
                                    "module retiré %s : %s" % (_q(slug), RETIRED_MODULES[slug][1])))
        elif slug not in catalogue["modules"]:
            problems.append(Problem(where, "unknown module `%s`: not in the catalogue" % slug,
                                    "module inconnu %s : absent du catalogue" % _q(slug)))
        elif type(value) is not bool:
            problems.append(Problem(where, "must be true or false", "doit valoir true ou false"))
    missing = [slug for slug in catalogue["modules"] if slug not in answers]
    if missing:
        problems.append(Problem("(answers)", "no answer for %s: answer every module"
                                % ", ".join("`%s`" % slug for slug in missing),
                                "aucune réponse pour %s : répondez pour chaque module"
                                % ", ".join(_q(slug) for slug in missing)))
    return problems


def block_from_answers(answers, catalogue):
    """The `features` block the answers give, each stamped with the catalogue's rev; (block, problems)."""
    problems = answers_problems(answers, catalogue)
    if problems:
        return None, problems
    block = {slug: {"on": answers[slug], "rev": module["rev"]} for slug, module in catalogue["modules"].items()}
    return block, block_problems(block, catalogue)


# --- paths -------------------------------------------------------------------------

def matches(pattern, path):
    """A trailing `/` is a prefix; anything else an fnmatch over the whole path."""
    if pattern.endswith("/"):
        return path.startswith(pattern)
    return fnmatch.fnmatchcase(path, pattern)


def active_off_patterns(on, catalogue):
    """The one selection of what an off module withholds: its `active` patterns, minus a `needed_by`
    path while one of its readers is on."""
    patterns = []
    for slug, module in catalogue["modules"].items():
        if on[slug]:
            continue
        needed = module.get("needed_by", {})
        patterns += [pattern for pattern in module["active"]
                     if not any(on[reader] for reader in needed.get(pattern, ()))]
    return patterns


def withheld(paths, on, catalogue):
    """The paths, in order, that an off module's `active` pattern matches."""
    patterns = active_off_patterns(on, catalogue)
    return [path for path in paths if any(matches(pattern, path) for pattern in patterns)]


def rules_off(on, catalogue):
    return [rule for slug, module in catalogue["modules"].items() if not on[slug] for rule in module["rules"]]


# --- the card ----------------------------------------------------------------------

def _join_fr(items):
    return items[0] if len(items) == 1 else "%s et %s" % (", ".join(items[:-1]), items[-1])


def requires_sentence(slug, catalogue):
    """The dependency sentence, generated from `requires`; "" when there is none."""
    names = [catalogue["modules"][dep]["name_fr"] for dep in catalogue["modules"][slug]["requires"]]
    if not names:
        return ""
    return "Nécessite %s %s." % ("le module" if len(names) == 1 else "les modules", _join_fr(names))


def card_lines(slug, catalogue, today=None):
    """The card, line by line; `today` is (oui|non|inconnu, signal) or None."""
    module = catalogue["modules"][slug]
    why = module["recommande_pourquoi"]
    lines = [
        "%s — %s" % (module["name_fr"], module["accroche"]),
        "C'est quoi : %s" % module["c_est_quoi"],
        "Ce que ça installe : %s" % module["installe"],
        "Par exemple : %s" % module["exemple"],
        "Au quotidien : %s" % module["quotidien"],
        "Si vous dites non : %s" % module["si_non"],
        "Coût : %s · Bénéfice : %s" % (module["cout"], module["benefice"]),
        "Recommandé : %s%s" % ("oui" if module["recommande"] else "non", ", " + why if why else "."),
    ]
    needs = requires_sentence(slug, catalogue)
    if needs:
        lines.append(needs)
    if today:
        lines.append("Aujourd'hui : %s (%s)" % today)
    return lines


def question_lead(slug, catalogue):
    """The one-line question: the module's name and the first sentence of `c_est_quoi`."""
    module = catalogue["modules"][slug]
    lead = module["c_est_quoi"].split(". ", 1)[0].rstrip(".")
    return "%s : %s." % (module["name_fr"], lead)


# --- the render hook ---------------------------------------------------------------

def validate_features(block, path):
    """The block, validated against the catalogue beside this file; raises the first problem through `_fail`."""
    try:
        catalogue = load_catalogue()
    except CatalogueError as err:
        _fail(path, BLOCK, "the catalogue is broken: %s" % err)
    problems = block_problems(block, catalogue)
    if problems:
        _fail(path, problems[0].where, problems[0].en)
    return selection(block, catalogue)
