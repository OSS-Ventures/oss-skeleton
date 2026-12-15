"""Constants, the refusal type and name validation shared by every debate module."""
import re

RUNS_ENV = "DEBATE_RUNS_DIR"
RUNS_DIRNAME = ".debates"
EFFORT_LEVELS = ("low", "medium", "high", "max")
DEFAULT_EFFORT = "medium"
MAX_TOPIC_BYTES = 20_000
MAX_PACKET_BYTES = 120_000
RUN_ID_RE = re.compile(r"^[0-9a-f]{16}$")
NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$")
VENDORS = ("claude", "codex")
ROLES = ("explorer", "verifier", "proposer", "debater", "judge", "premortem", "writer")
FACT_STATUSES = ("unchecked", "verified", "refuted", "unverifiable")
CHECKED_STATUSES = FACT_STATUSES[1:]  # each needs an independent verifier
PROVENANCE_KINDS = ("file_line", "url_quote", "command")
FLIP_KINDS = ("new_evidence", "reasoning_correction")
ORDERS = ("AB", "BA")
MIN_IDENTITY_LEN = 3  # shorter names would corrupt text when scrubbed out of packets
ANON_DROP_KEYS = frozenset({"author", "model", "vendor", "found_by", "verified_by", "judge"})
REDACTED = "[redacted]"
ADVISORY_TOKENS_PER_CALL = 30_000
ADVISORY_NOTE = "Advisory only: a rough per-call average, not enforced. Hard limits are max_calls and rounds."
FIXED_TAIL_CALLS = 4  # decisive-claim checks, pre-mortem, writer
FACT_IDENTITY_KEYS = ("text", "provenance", "found_by")  # what a verdict may never change about a fact
PERSONAS = ("skeptic", "pragmatist", "contrarian")

# Effort table (references/effort.md mirrors it): ceilings, scaling breadth and verification.
EFFORTS = {
    "low": {"explorers": 0, "contest_rounds": 0, "judges_per_order": 1, "max_calls": 24,
            "verification": "decisive claims", "second_verifier": False,
            "proposers": [("claude", "opus", None), ("codex", "gpt-6.1-sol", None)]},
    "medium": {"explorers": 2, "contest_rounds": 1, "judges_per_order": 1, "max_calls": 48,
               "verification": "ledger + decisive claims", "second_verifier": False,
               "proposers": [("claude", "fable", None), ("claude", "opus", None),
                             ("codex", "gpt-6.1-sol", None)]},
    "high": {"explorers": 4, "contest_rounds": 1, "judges_per_order": 2, "max_calls": 90,
             "verification": "ledger + decisive claims",
             "second_verifier": False,
             "proposers": [("claude", "fable", None), ("claude", "opus", None),
                           ("codex", "gpt-6.1-sol", None), ("codex", "gpt-6.1-sol", PERSONAS[0])]},
    "max": {"explorers": 6, "contest_rounds": 2, "judges_per_order": 2, "max_calls": 160,
            "verification": "ledger + decisive claims + second verifier per decisive claim",
            "second_verifier": True,
            "proposers": [("claude", "fable", None), ("claude", "opus", None), ("claude", "sonnet", None)]
            + [("codex", "gpt-6.1-sol", persona) for persona in PERSONAS]},
}


class DebateError(Exception):
    """A refusal with a message meant for the person running the skill."""


def require_name(value, what):
    if not isinstance(value, str) or not NAME_RE.match(value):
        raise DebateError(f"{what} must match {NAME_RE.pattern}: {value!r}")
    return value


def require_identity(value, what):
    """A name that is scrubbed from packets: a valid name of at least MIN_IDENTITY_LEN characters."""
    require_name(value, what)
    if len(value) < MIN_IDENTITY_LEN:
        raise DebateError(f"{what} must be at least {MIN_IDENTITY_LEN} characters (it is scrubbed from packets): {value!r}")
    return value

