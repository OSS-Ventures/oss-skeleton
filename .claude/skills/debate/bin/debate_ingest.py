"""Ingest: raw model output into validated, persisted proposals, facts, checks, flips and judgements."""
import json
import re
from pathlib import Path

from debate_core import (CHECKED_STATUSES, DebateError, FACT_IDENTITY_KEYS, FACT_STATUSES, FLIP_KINDS, NAME_RE,
                         PROVENANCE_KINDS, VENDORS, require_identity, require_name)
from debate_store import (emit, labels_path, load_plan, note_round, participant_key, pending_rounds, read_json,
                          read_judgements, record_identities, require_open, require_vendor_allowed, run_lock,
                          run_path, valid_ids, write_json)

# A claim handle is "A.1" plus the dispatch's nonce ("A.1-3fa9c2d1"): a reply is tied to the packet that showed it,
# so an old reply naming "A.1" can never bind to the next packet's "A.1". The bare form parses, and is then refused as
# not dispatched.
HANDLE_RE = re.compile(r"^[A-Z]+\.[1-9][0-9]*(?:-[0-9a-f]{8})?$")
RESERVED_PROPOSAL_IDS = ("ledger",)  # packets read any file named ledger.json as the fact ledger
PROPOSAL_KEYS = ("position", "claims", "assumptions", "risks", "confidence")
CLAIM_KEYS = ("text", "fact_ids", "reasoning")
FLIP_FIELDS = ("kind", "detail")
MALFORMED_CLIP = 40  # characters of a malformed id kept in an error
MALFORMED_KEPT = 100  # malformed ids kept in ingest.json
UNKNOWN_SHOWN = 3  # ids named in the one-line error of an unknown citation

FENCE_RE = re.compile(r"```json[ \t]*\r?\n(.*?)\r?\n[ \t]*```", re.DOTALL)


def extract_block(text):
    """The last fenced ```json block, parsed; DebateError when absent or unparsable."""
    blocks = FENCE_RE.findall(text)
    if not blocks:
        raise DebateError("no fenced json block found")
    try:
        return json.loads(blocks[-1])
    except json.JSONDecodeError as exc:
        raise DebateError(f"fenced json block does not parse: {exc}")


def is_str_list(value):
    return isinstance(value, list) and all(isinstance(v, str) for v in value)


def validate_claim(claim, index):
    if not isinstance(claim, dict):
        return [f"claims[{index}] must be an object"]
    errors = []
    if not (isinstance(claim.get("text"), str) and claim["text"].strip()):
        errors.append(f"claims[{index}].text must be a non-empty string")
    if not is_str_list(claim.get("fact_ids")):
        errors.append(f"claims[{index}].fact_ids must be a list of strings")
    if not isinstance(claim.get("reasoning"), str):
        errors.append(f"claims[{index}].reasoning must be a string")
    return errors


def malformed_fact_ids(obj):
    """Cited ids that are not short names (a citation is a name, never prose), across every claim."""
    claims = obj.get("claims") if isinstance(obj, dict) else None
    if not isinstance(claims, list):
        return []
    return [fid for c in claims if isinstance(c, dict) and is_str_list(c.get("fact_ids"))
            for fid in c["fact_ids"] if not NAME_RE.match(fid)]


def clip(text, limit=MALFORMED_CLIP):
    return text if len(text) <= limit else text[:limit] + "..."


def validate_proposal(obj):
    if not isinstance(obj, dict):
        return ["proposal must be a JSON object"]
    errors = []
    if not (isinstance(obj.get("position"), str) and obj["position"].strip()):
        errors.append("position must be a non-empty string")
    claims = obj.get("claims")
    if not isinstance(claims, list) or not claims:
        errors.append("claims must be a non-empty list")
    else:
        for i, claim in enumerate(claims):
            errors += validate_claim(claim, i)
    for key in ("assumptions", "risks"):
        if not is_str_list(obj.get(key)):
            errors.append(f"{key} must be a list of strings")
    malformed = malformed_fact_ids(obj)
    if malformed:  # one bounded line however many claims cite one; ingest.json keeps a bounded detail list
        shown = ", ".join(repr(clip(m)) for m in malformed[:UNKNOWN_SHOWN])
        errors.append(f"{len(malformed)} cited fact id(s) are not short names ({NAME_RE.pattern}) (first: {shown})")
    conf = obj.get("confidence")
    if isinstance(conf, bool) or not isinstance(conf, (int, float)) or not 0 <= conf <= 1:
        errors.append("confidence must be a number between 0 and 1")
    return errors


FILE_LINE_RE = re.compile(r"^\S.*:\d+(?:-\d+)?(?:,\d+(?:-\d+)?)*$")


def is_filled(value):
    return isinstance(value, str) and bool(value.strip())


def validate_provenance(prov):
    if not (isinstance(prov, dict) and prov.get("kind") in PROVENANCE_KINDS):
        raise DebateError(f"fact.provenance needs a kind in {PROVENANCE_KINDS}")
    kind, ref = prov["kind"], prov.get("ref")
    if not is_filled(ref):
        raise DebateError("fact.provenance.ref must be a non-blank string")
    if kind == "file_line" and not FILE_LINE_RE.match(ref.strip()):
        raise DebateError(f"a file_line ref must look like path:line or path:start-end: {ref!r}")
    if kind in ("file_line", "url_quote") and not is_filled(prov.get("quote")):
        raise DebateError(f"a {kind} provenance needs a non-blank quote")
    if kind == "command" and not (is_filled(prov.get("output")) or is_filled(prov.get("quote"))):
        raise DebateError("a command provenance needs a non-blank output (or quote)")


def validate_fact(obj):
    if not isinstance(obj, dict):
        raise DebateError("fact must be an object")
    if not (isinstance(obj.get("id"), str) and NAME_RE.match(obj["id"])):
        raise DebateError("fact.id must be a short name")
    if not (isinstance(obj.get("text"), str) and obj["text"].strip()):
        raise DebateError("fact.text must be a non-empty string")
    validate_provenance(obj.get("provenance"))
    if obj.get("status") not in FACT_STATUSES:
        raise DebateError(f"fact.status must be one of {FACT_STATUSES}")
    if not obj.get("found_by"):
        raise DebateError("fact.found_by is required")
    require_identity(obj["found_by"], "fact.found_by")
    if obj["status"] in CHECKED_STATUSES:
        if not obj.get("verified_by") or obj["verified_by"] == obj["found_by"]:
            raise DebateError("a checked fact (verified, refuted or unverifiable) needs verified_by, "
                              "and it must differ from found_by")
    elif obj.get("verified_by") is not None:
        raise DebateError("an unchecked fact cannot carry verified_by: only a verdict names a verifier")
    if obj.get("verified_by") is not None:
        require_identity(obj["verified_by"], "fact.verified_by")
    if "flagged" in obj and not isinstance(obj["flagged"], bool):
        raise DebateError("fact.flagged must be true or false")
    return obj


def check_fact_update(old, new):
    """A re-ingested id may only change its verdict, never the fact it names."""
    if old is not None and any(old.get(k) != new.get(k) for k in FACT_IDENTITY_KEYS):
        raise DebateError(f"fact id {new['id']!r} already names a different fact: use a new id "
                          "(explorer ids are prefixed with the explorer's name, e.g. ex1-f3)")


def with_flag_kept(old, new):
    """A flag raised on a fact stays raised: a verdict may add one, never clear it."""
    return {**new, "flagged": True} if (old or {}).get("flagged") or new.get("flagged") else new


def verifier_meta(run_dir, args, what):
    """The meta of the verifier packet built for the reader: the only trusted source of what was dispatched."""
    if not args.reader:
        raise DebateError(f"{what} needs --reader <name>: the reader of the verifier packet it answers")
    meta = (read_json(labels_path(run_dir, require_name(args.reader, "--reader"))) or {}).get("_verifier")
    if not meta:
        raise DebateError(f"reader {args.reader!r} has no verifier packet: build one with "
                          "`packet --role verifier --reader <name> --include ledger.json`")
    stated = getattr(args, "packet", None)
    if stated is not None and stated != meta.get("packet_id"):
        raise DebateError(f"--packet {stated!r} is a superseded dispatch: the reader's current verifier packet is "
                          f"{meta.get('packet_id')!r}")
    return meta


def mark_answered(run_dir, reader, facts=(), handles=()):
    """Record in the reader's verifier packet meta which dispatched facts and claim handles now have their answer."""
    path = labels_path(run_dir, reader)
    labels = read_json(path)
    meta = labels["_verifier"]
    write_json(path, {**labels, "_verifier": {
        **meta, "answered_facts": sorted(set(meta.get("answered_facts") or []) | set(facts)),
        "answered_handles": sorted(set(meta.get("answered_handles") or []) | set(handles))}})


def bind_verifier(stated, reader, what):
    if stated not in (None, reader):
        raise DebateError(f"{what} {stated!r} contradicts the verifier packet's reader {reader!r}: "
                          "the verifier is the dispatched reader, never the model's claim")
    return reader


def check_dispatched_fact(meta, fact):
    """A verdict names a fact that sat, with this identity, in the reader's verifier packet."""
    sent = (meta.get("facts") or {}).get(fact.get("id"))
    if sent is None or any(sent.get(k) != fact.get(k) for k in FACT_IDENTITY_KEYS):
        raise DebateError(f"fact {fact.get('id')!r} was not dispatched to reader {meta['reader']!r} as stated: a verdict "
                          "binds to a fact in the reader's verifier packet (`--include ledger.json`)")


def bind_verdicts(run_dir, facts, args):
    """Facts with a verdict get the packet's reader as verified_by; unchecked facts pass through."""
    out = []
    for fact in facts:
        if isinstance(fact, dict) and fact.get("status") in CHECKED_STATUSES:
            meta = verifier_meta(run_dir, args, "a fact verdict")
            check_dispatched_fact(meta, fact)
            fact = {**fact, "verified_by": bind_verifier(fact.get("verified_by"), meta["reader"], "fact.verified_by")}
        out.append(fact)
    return out


def bind_finder(fact, reader):
    """An explorer's fact: its finder is the reader, and its id carries the reader's name as a prefix."""
    stated = fact.get("found_by")
    if stated not in (None, reader):
        raise DebateError(f"fact.found_by {stated!r} contradicts --reader {reader!r}: the finder is the reader "
                          "of the explorer reply, never the model's claim")
    fid = fact.get("id")
    if not (isinstance(fid, str) and fid.startswith(f"{reader}-")):
        raise DebateError(f"fact id {fid!r} must start with the reader's name: `{reader}-`")
    return {**fact, "found_by": reader}


def bind_finders(facts, args):
    """Unchecked facts are an explorer's reply: found_by is bound to --reader, which they therefore require."""
    out = []
    for fact in facts:
        if isinstance(fact, dict) and fact.get("status") == "unchecked":
            if not args.reader:
                raise DebateError("an unchecked fact (an explorer reply) needs --reader <explorer>: the finder")
            fact = bind_finder(fact, require_identity(args.reader, "--reader"))
        out.append(fact)
    return out


def settle_verdict(old, new):
    """The fact to store: a checked verdict is never downgraded, and a differing verdict from another verifier is
    a conflict for the orchestrator to decide, never a last write; the same verdict keeps its first verifier."""
    if old is None or old["status"] not in CHECKED_STATUSES:
        return new
    if new["status"] not in CHECKED_STATUSES:
        raise DebateError(f"fact {new['id']!r} is already {old['status']}: it cannot be downgraded to unchecked")
    if old.get("verified_by") == new.get("verified_by"):
        return new
    if old["status"] != new["status"]:
        raise DebateError(f"verdict conflict on fact {new['id']!r}: {old['verified_by']!r} found it {old['status']}, "
                          f"{new['verified_by']!r} found it {new['status']}; the orchestrator decides, "
                          "nothing was written")
    return {**old, "flagged": True} if new.get("flagged") else old


def ingest_fact(run_dir, obj, args):
    facts = bind_verdicts(run_dir, bind_finders(obj if isinstance(obj, list) else [obj], args), args)
    ledger = read_json(run_dir / "ledger.json", {"facts": []})
    by_id = {f["id"]: f for f in ledger["facts"]}
    for fact in facts:
        old = by_id.get(validate_fact(fact)["id"])
        check_fact_update(old, fact)
        by_id[fact["id"]] = with_flag_kept(old, settle_verdict(old, fact))
    record_identities(run_dir, *(n for f in facts for n in (f["found_by"], f.get("verified_by")) if n))
    write_json(run_dir / "ledger.json", {"facts": [by_id[k] for k in sorted(by_id)]})
    answered = [f["id"] for f in facts if f["status"] in CHECKED_STATUSES]
    if answered:
        mark_answered(run_dir, args.reader, facts=answered)
    return {"facts": sorted(by_id)}


def check_shape(item):
    if not isinstance(item, dict):
        raise DebateError("decisive check must be an object")
    if not (isinstance(item.get("handle"), str) and HANDLE_RE.match(item["handle"])):
        raise DebateError("decisive needs the claim's handle from its verifier packet (e.g. \"A.1-3fa9c2d1\")")
    if not isinstance(item.get("passed"), bool):
        raise DebateError("decisive needs passed (bool)")
    for key in ("claim", "proposal"):  # optional: when given, they must agree with the handle
        if key in item and not isinstance(item[key], str):
            raise DebateError(f"decisive.{key} must be a string when given")


def dispatched_claim(meta, valid, item):
    """(proposal id, the claim's exact text) for a check: its handle must be one dispatched to the reader; claim
    text and proposal, when stated, must match what the packet showed for that handle."""
    matches = [s for s in meta.get("dispatched") or [] if s.get("handle") == item["handle"]]
    if not matches:
        raise DebateError(f"decisive check names handle {item['handle']!r}, which was not dispatched to reader "
                          f"{meta['reader']!r}: a check answers a claim in its verifier packet (`--claims`)")
    if len(matches) > 1:
        raise DebateError(f"handle {item['handle']!r} is ambiguous in the packet of reader {meta['reader']!r}")
    sent = matches[0]
    if sent["proposal"] not in valid:
        raise DebateError(f"handle {item['handle']!r} names a proposal that is no longer valid")
    if "claim" in item and item["claim"] not in (sent["claim"], sent["shown"]):
        raise DebateError(f"decisive.claim does not match the text shown for handle {item['handle']!r}: "
                          f"{sent['shown']!r}")
    if "proposal" in item and item["proposal"] not in (sent["proposal"], sent["label"]):
        raise DebateError(f"decisive.proposal contradicts handle {item['handle']!r} ({sent['label']})")
    return sent["proposal"], sent["claim"]


def ingest_decisive(run_dir, obj, args):
    """One check or a list, validated all-or-nothing: either every check is stored or none."""
    items = obj if isinstance(obj, list) else [obj]
    if not items:
        raise DebateError("decisive needs at least one check")
    meta = verifier_meta(run_dir, args, "a decisive check")
    for item in items:
        check_shape(item)
    handles = [item["handle"] for item in items]
    if len(set(handles)) != len(handles):
        raise DebateError("ambiguous reply: a handle is answered more than once")
    authors, valid = read_json(run_dir / "authors.json", {}), valid_ids(run_dir)
    stored = []
    for item in items:
        verifier = bind_verifier(item.get("verifier"), meta["reader"], "decisive.verifier")
        pid, claim = dispatched_claim(meta, valid, item)
        require_identity(verifier, "decisive.verifier")
        if verifier == authors.get(pid, {}).get("author"):
            raise DebateError("the verifier must not be the agent that made the claim")
        stored.append({**item, "proposal": pid, "claim": claim, "verifier": verifier})
    checks = read_json(run_dir / "decisive.json", [])
    write_json(run_dir / "decisive.json", checks + stored)
    mark_answered(run_dir, meta["reader"], handles=handles)
    record_identities(run_dir, meta["reader"])
    return {"checks": len(checks) + len(stored)}


def ingest_flip(run_dir, obj, _args):
    if not isinstance(obj, dict) or obj.get("proposal") not in valid_ids(run_dir):
        raise DebateError("flip must name a valid proposal")
    if obj.get("kind") not in FLIP_KINDS or not obj.get("detail"):
        raise DebateError(f"flip.kind must be one of {FLIP_KINDS} and carry a detail")
    if not is_filled(obj.get("author")):
        raise DebateError("flip.author is required: the judge-independence check reads it")
    append_flip(run_dir, obj)
    return {"logged": True}


def judge_packet_meta(run_dir, reader):
    """The pair and order a judge packet was built with: the only trusted source for a judgement's."""
    labels = read_json(labels_path(run_dir, require_name(reader, "--reader")))
    meta = labels.get("_judge") if labels else None
    if not meta:
        raise DebateError(f"reader {reader!r} has no judge packet: build one with `packet --role judge --order`")
    if not (meta.get("judge") and meta.get("vendor")):
        raise DebateError(f"the judge packet of {reader!r} records no judge identity: rebuild it with --vendor")
    if meta.get("ingested"):
        raise DebateError(f"the judge packet of {reader!r} already has its judgement: build a new packet")
    return meta


def check_judgement(obj, meta, valid):
    if not isinstance(obj, dict):
        raise DebateError("judgement must be an object")
    pair = meta["pair"]
    if not all(p in valid for p in pair):
        raise DebateError("judgement.pair must be two distinct valid proposal ids")
    if "pair" in obj and not (isinstance(obj["pair"], list) and sorted(map(str, obj["pair"])) == pair):
        raise DebateError(f"judgement.pair contradicts the judge packet's pair {pair}")
    if "order" in obj and obj["order"] != meta["order"]:
        raise DebateError(f"judgement.order contradicts the judge packet's order {meta['order']}")
    if obj.get("winner") not in (*pair, "tie"):
        raise DebateError("judgement.winner must be one of the pair or 'tie'")
    if not (isinstance(obj.get("rationale"), str) and obj["rationale"].strip()):
        raise DebateError("judgement.rationale must be a non-empty string")
    for key in ("judge", "vendor"):  # identity is the packet's, never the model's claim
        if key in obj and obj[key] != meta[key]:
            raise DebateError(f"judgement.{key} contradicts the judge packet's {key} {meta[key]!r}")


def check_judge_independence(run_dir, meta):
    judge = meta["judge"]
    authors = {e["author"] for e in read_json(run_dir / "authors.json", {}).values()}
    flips = run_dir / "flips.jsonl"
    if flips.exists():
        authors |= {json.loads(line).get("author") for line in flips.read_text(encoding="utf-8").splitlines()}
    if judge in authors:
        raise DebateError(f"judge {judge!r} authored a proposal or flip: judges must be fresh")
    for earlier in read_judgements(run_dir):
        if (earlier["judge"] == judge and earlier["pair"] == meta["pair"]
                and earlier["order"] != meta["order"]):
            raise DebateError(f"judge {judge!r} already judged this pair in the other order")


def ingest_judgement(run_dir, obj, args):
    meta = judge_packet_meta(run_dir, args.reader)
    check_judgement(obj, meta, valid_ids(run_dir))
    check_judge_independence(run_dir, meta)
    folder = run_dir / "judgements"
    folder.mkdir(exist_ok=True)
    name = f"{len(list(folder.glob('*.json'))) + 1:03d}.json"
    write_json(folder / name, {**obj, "pair": meta["pair"], "order": meta["order"],
                               "judge": meta["judge"], "vendor": meta["vendor"],
                               "snapshot": meta.get("snapshot")})  # the evidence the judge was shown
    labels = read_json(labels_path(run_dir, args.reader))
    write_json(labels_path(run_dir, args.reader), {**labels, "_judge": {**meta, "ingested": True}})
    record_identities(run_dir, meta["judge"])
    return {"judgement": name}


def check_first_proposal(run_dir, args):
    """One valid initial proposal per participant: only an invalid earlier reply may be replaced."""
    valid = set(valid_ids(run_dir))
    for pid, entry in read_json(run_dir / "authors.json", {}).items():
        if pid in valid and (entry["author"], entry["vendor"]) == (args.author, args.vendor):
            raise DebateError(f"participant {args.author}/{args.vendor} already has a valid initial proposal "
                              f"({pid}): after the initial tally it revises with --revises")


def check_revision_root(run_dir, args):
    """The participant's original proposal for `--revises`: a valid proposal (or valid revision of one) whose
    root sat in the frozen initial tally."""
    revisions = read_json(run_dir / "revisions.json", {})
    status = read_json(run_dir / "ingest.json", {})
    if args.revises not in status:
        raise DebateError(f"--revises names an unknown proposal: {args.revises!r}")
    if not status[args.revises]["valid"]:
        raise DebateError(f"--revises must name a valid proposal: {args.revises!r} was an invalid reply")
    root = revisions.get(args.revises, {"root": args.revises})["root"]
    if root not in {a["proposal"] for a in read_json(run_dir / "tally.json")["assignments"]}:
        raise DebateError(f"--revises {args.revises!r} does not descend from a proposal in the frozen tally")
    original = read_json(run_dir / "authors.json", {})[root]
    if (original["author"], original["vendor"]) != (args.author, args.vendor):
        raise DebateError("a revision must come from the same participant (author and vendor) as the original")
    return root


def check_round_dispatched(run_dir, args):
    """A revision answers a debater round: one dispatched to this participant and not yet answered."""
    if not load_plan(run_dir)["contest_rounds"]:
        raise DebateError("the plan has no contest round at this effort: revisions are refused")
    if not pending_rounds(run_dir, participant_key({"author": args.author, "vendor": args.vendor})):
        raise DebateError(f"no debater packet is outstanding for participant {args.author}/{args.vendor}: "
                          "a revision answers a dispatched round (`packet --role debater --round N`)")


def check_revision(run_dir, args):
    """After the initial tally every proposal revises one participant's earlier one; before, none does."""
    frozen = (run_dir / "tally.json").exists()
    if not args.revises:
        if frozen:
            raise DebateError("a proposal ingested after the initial tally must carry --revises <id>")
        check_first_proposal(run_dir, args)
        return None
    if not frozen:
        raise DebateError("--revises is only valid after the initial tally")
    root = check_revision_root(run_dir, args)
    check_round_dispatched(run_dir, args)
    revisions = read_json(run_dir / "revisions.json", {})
    seq = 1 + max([v["seq"] for v in revisions.values() if v["root"] == root], default=0)
    return {"root": root, "seq": seq}


def parse_proposal_text(text):
    """A plain proposal reply: (proposal object, no flip)."""
    return extract_block(text), None


def parse_debater_text(text):
    """A debater reply `{"proposal": {...}, "flip": {...}|null}`: (proposal object, flip or None)."""
    obj = extract_block(text)
    if not isinstance(obj, dict) or "proposal" not in obj:
        raise DebateError('a debater reply must be {"proposal": {...}, "flip": {...} or null}')
    return obj["proposal"], obj.get("flip")


def validate_flip(flip):
    if flip is None:
        return []
    if not isinstance(flip, dict):
        return ["flip must be an object or null"]
    if flip.get("kind") not in FLIP_KINDS or not (isinstance(flip.get("detail"), str) and flip["detail"].strip()):
        return [f"flip.kind must be one of {FLIP_KINDS} and carry a detail"]
    return []


def canonical_proposal(obj):
    """Only the validated structural fields survive: an extra key (an `id` or `fact_ids` that is not a claim's)
    would escape the scrubbing that exempts those names."""
    claims = [{k: c[k] for k in CLAIM_KEYS} for c in obj["claims"]]
    return {**{k: obj[k] for k in PROPOSAL_KEYS if k != "claims"}, "claims": claims}


def unknown_fact_ids(obj, run_dir):
    """The cited fact ids the ledger does not hold: citations are structural, so each must name a real fact."""
    known = {f["id"] for f in read_json(run_dir / "ledger.json", {"facts": []})["facts"]}
    return sorted({fid for c in obj["claims"] for fid in c["fact_ids"]} - known)


def record_proposal(run_dir, text, args, parse):
    pid = require_name(args.id, "--id")
    if pid.lower() in RESERVED_PROPOSAL_IDS:
        raise DebateError(f"--id {pid!r} is reserved: a file of that name is read as the fact ledger")
    if args.vendor not in VENDORS:
        raise DebateError(f"--vendor must be one of {VENDORS}")
    require_vendor_allowed(run_dir, args.vendor, "proposal")
    for flag in ("author", "model"):
        require_identity(getattr(args, flag), f"--{flag}")
    status = read_json(run_dir / "ingest.json", {})
    if pid in status:
        raise DebateError(f"proposal id already ingested: {pid}")
    revision = check_revision(run_dir, args)
    if revision:
        write_json(run_dir / "revisions.json", {**read_json(run_dir / "revisions.json", {}), pid: revision})
    (run_dir / "raw").mkdir(exist_ok=True)
    (run_dir / "raw" / f"{pid}.txt").write_text(text, encoding="utf-8")
    authors = read_json(run_dir / "authors.json", {})
    write_json(run_dir / "authors.json", {**authors, pid: {
        "author": args.author, "model": args.model, "vendor": args.vendor}})
    errors, parsed, flip, unknown = [], None, None, []
    try:
        parsed, flip = parse(text)
        errors = validate_proposal(parsed) + validate_flip(flip)
        if not errors:
            parsed = canonical_proposal(parsed)
            flip = None if flip is None else {k: flip[k] for k in FLIP_FIELDS}
            unknown = unknown_fact_ids(parsed, run_dir)
            if unknown:  # one bounded line; the full list is kept beside it in ingest.json, never in a packet
                shown = ", ".join(unknown[:UNKNOWN_SHOWN])
                errors = [f"{len(unknown)} cited fact id(s) are not in the ledger (first: {shown})"]
    except DebateError as exc:
        errors = [str(exc)]
    if not errors:  # the proposal and its flip are persisted together or not at all
        write_json(run_dir / "proposals" / f"{pid}.json", {**parsed, "id": pid})
        if flip is not None:
            append_flip(run_dir, {**flip, "proposal": pid, "author": args.author})
    entry = {"valid": not errors, "errors": errors}
    if unknown:
        entry["unknown_fact_ids"] = unknown
    malformed = malformed_fact_ids(parsed)
    if malformed:
        entry["malformed_fact_ids"] = [clip(m, 80) for m in malformed[:MALFORMED_KEPT]]
    write_json(run_dir / "ingest.json", {**status, pid: entry})
    if revision and not errors:  # a valid revision answers the participant's oldest outstanding round
        key = participant_key({"author": args.author, "vendor": args.vendor})
        note_round(run_dir, key, "completed", pending_rounds(run_dir, key)[0])
    return {"id": pid, "valid": not errors, "errors": errors}


def append_flip(run_dir, flip):
    with open(run_dir / "flips.jsonl", "a", encoding="utf-8") as handle:
        handle.write(json.dumps(flip, sort_keys=True) + "\n")


def ingest_proposal(run_dir, text, args):
    return record_proposal(run_dir, text, args, parse_proposal_text)


def ingest_debater(run_dir, text, args):
    return record_proposal(run_dir, text, args, parse_debater_text)


INGEST_BLOCK_HANDLERS = {"fact": ingest_fact, "decisive": ingest_decisive,
                         "flip": ingest_flip, "judgement": ingest_judgement}


RAW_TEXT_HANDLERS = {"proposal": ingest_proposal, "debater": ingest_debater}


def cmd_ingest(args):
    run_dir = run_path(args.run)
    for flag in ("id", "revises"):  # one spelling per proposal id: P1 and p1 are the same file on some systems
        if isinstance(getattr(args, flag, None), str):
            setattr(args, flag, getattr(args, flag).lower())
    path = Path(args.file)
    if not path.is_file():
        raise DebateError(f"--file is not a regular file: {args.file}")
    text = path.read_text(encoding="utf-8")
    with run_lock(run_dir):  # every handler is a read-modify-write of run files
        require_open(run_dir)
        if args.kind in RAW_TEXT_HANDLERS:
            emit(RAW_TEXT_HANDLERS[args.kind](run_dir, text, args))
        elif args.kind in INGEST_BLOCK_HANDLERS:
            emit(INGEST_BLOCK_HANDLERS[args.kind](run_dir, extract_block(text), args))
        else:
            raise DebateError(f"--kind must be one of {sorted(RAW_TEXT_HANDLERS) + sorted(INGEST_BLOCK_HANDLERS)}")
