#!/usr/bin/env bash
# Tests for the skeleton-sync skill's SKILL.md: it names only the features subcommands and sync flags of
# the catalogue's seams, carries the French strings the human reads, and writes nothing inside the
# project or the skeleton checkout except through the sync itself.
# Hermetic: reads files only. Run: bash .claude/skills/skeleton-sync/skeleton-sync.test.sh
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SKILL=$HERE/SKILL.md
PASS=0; FAIL=0
check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}
eq() { [ "$1" = "$2" ]; }
none() { [ -z "$1" ]; }
has() { grep -qF -- "$1" "$SKILL"; }

# The seams, as the wave-1 plan fixes them: the CLI of .skeleton/features and the flags of .skeleton/sync.
# A subcommand or flag the skill names outside these lists is one no lot builds.
FEATURES_SUBCOMMANDS="selected check pending questions apply describe withheld suites rules-off"
FEATURES_FLAGS="--answers --project --format --config --catalogue"
SYNC_FLAGS="--features-from --preview --retire --replace-owned"
MAKE_TARGETS="skeleton-update-prepare"

# scan <mode>: one python pass over SKILL.md (or over stdin when SKILL_STDIN=1), printing offenders.
# read -d '': bash 3.2 misparses a heredoc inside $(…).
IFS= read -r -d '' SCAN_PY <<'PY'
import os, re, sys
mode, path, subs, fflags, sflags, mtargets = sys.argv[1:7]
mtargets = set(mtargets.split())
subs, fflags, sflags = set(subs.split()), set(fflags.split()), set(sflags.split())
text = sys.stdin.read() if os.environ.get("SKILL_STDIN") == "1" else open(path, encoding="utf-8").read()
lines = text.splitlines()

def code_lines():
    """Lines inside ```bash fences, with their step heading."""
    fence, step = None, ""
    for line in lines:
        if line.startswith("## "):
            step = line
        if line.startswith("```"):
            fence = None if fence is not None else line[3:].strip()
            continue
        if fence == "bash":
            yield step, line.split("  #", 1)[0]

TREE = re.compile(r'\$\{?(P|SK)\b')
WRITE = re.compile(
    r'(^|[^0-9&<])>>?(?!&)\s*[^ ]|\btee\b|\b(cp|mv|rm|rmdir|mkdir|touch|ln|install|chmod|truncate|dd)\s'
    r'|\bsed\s+-i|\bperl\s+-[a-z]*i|\bgit\b.*\b(add|commit|checkout|switch|stash|reset|clean|branch|push|pull|merge|rebase|restore|rm|mv|tag|init|config)\b'
    r'|features"?\s+apply\b'
    r'|\bmake\b.*\bskeleton-update(?![\w-])')
SYNC = re.compile(r'\.skeleton/sync"?\s+--')  # an invocation, not a mention

if mode == "subcommands":
    named = set(re.findall(r'\.skeleton/features"?\s+([a-z][a-z-]*)', text))
    named |= set(re.findall(r'`features ([a-z][a-z-]*)', text))
    print(" ".join(sorted(named - subs)))
elif mode == "named":
    named = set(re.findall(r'\.skeleton/features"?\s+([a-z][a-z-]*)', text))
    named |= set(re.findall(r'`features ([a-z][a-z-]*)', text))
    print(" ".join(sorted(named)))
elif mode == "flags":
    bad = []
    for line in lines:
        if re.search(r'\bgit\b', line) or not re.search(r'features|sync', line):
            continue
        allowed = sflags | fflags
        if SYNC.search(line) and "`" not in line:
            allowed = sflags
        elif re.search(r'\.skeleton/features', line) and "`" not in line:
            allowed = fflags
        bad += [f for f in re.findall(r'(?<![\w-])--[a-z][a-z-]*', line) if f not in allowed]
    print(" ".join(sorted(set(bad))))
elif mode == "retire":
    print("\n".join(l for l in lines if re.search(r'--retire(?! module-| <group>)', l)))
elif mode == "writes":
    # Every code line that names $P or $SK and could write there, other than a sync invocation.
    print("\n".join(l for _s, l in code_lines() if TREE.search(l) and WRITE.search(l) and not SYNC.search(l)))
elif mode == "scratch":
    # SCRATCH and A are defined, and never from $P or $SK.
    defs = {m.group(1): l for _s, l in code_lines() for m in [re.match(r'\s*(SCRATCH|A)=', l)] if m}
    print("\n".join([f"missing {k}" for k in ("SCRATCH", "A") if k not in defs]
                    + [l for l in defs.values() if TREE.search(l)]))
elif mode == "realsync":
    # The step of every sync invocation without --preview.
    print("\n".join(s for s, l in code_lines() if SYNC.search(l) and "--preview" not in l))
elif mode == "previewsync":
    print("\n".join(s for s, l in code_lines() if SYNC.search(l) and "--preview" in l))
elif mode == "nofrom":
    print("\n".join(l for _s, l in code_lines() if SYNC.search(l) and "--features-from" not in l))
elif mode == "maketargets":
    # Every target a bash fence passes to make: a bare word after `make`, flags and VAR=value skipped.
    named = set()
    for _s, l in code_lines():
        m = re.search(r'\bmake\b(.*)', l)
        if m:
            named |= {w for w in m.group(1).split() if re.fullmatch(r'[a-z][a-z0-9-]*', w)}
    print(" ".join(sorted(named - mtargets)))
elif mode == "steps":
    print(" ".join(m.group(1) for l in lines for m in [re.match(r'^## (\d+)\. ', l)] if m))
PY
scan() { python3 -I -c "$SCAN_PY" "$1" "$SKILL" "$FEATURES_SUBCOMMANDS" "$FEATURES_FLAGS" "$SYNC_FLAGS" "$MAKE_TARGETS"; }

echo "skeleton-sync: frontmatter"
check "the name is skeleton-sync" grep -qx 'name: skeleton-sync' "$SKILL"
check "the description says it never applies anything without consent" \
    grep -q '^description: .*Never applies anything without consent' "$SKILL"

echo "skeleton-sync: only the seams"
check "every features subcommand named is in the seams (extra: $(scan subcommands))" none "$(scan subcommands)"
for sub in questions check; do
    check "the skill runs features $sub" grep -qw "$sub" <<<"$(scan named)"
done
check "the skill never runs features apply in a command" none "$(grep -nE 'features"? +apply' "$SKILL")"
check "every features and sync flag named is in the seams (extra: $(scan flags))" none "$(scan flags)"
check "every make target a bash fence names is in the seams (extra: $(scan maketargets))" none "$(scan maketargets)"
check "--retire is only ever passed module-<slug> or <group>" none "$(scan retire)"
for s in 'is-skeleton' 'skeleton-update-prepare' 'SKELETON_UPDATE_OUT' '« Synchroniser depuis ce commit du squelette ? »' \
         '« Où se trouve la copie du squelette ? »'; do
    check "step 1 names $s" has "$s"
done
check "the first prepare call passes REF through the environment, empty" \
    has 'REF= SKELETON_UPDATE_OUT="$OUT" make -s --no-print-directory -C "$P" skeleton-update-prepare'
check "the second prepare call passes REF through the environment" \
    has 'REF="$REF" SKELETON_UPDATE_OUT="$OUT" make -s --no-print-directory -C "$P" skeleton-update-prepare'
check "no bash line gives REF on make's command line" none "$(grep -nE 'skeleton-update-prepare +REF=' "$SKILL")"
check "step 1 says what an is-skeleton exit other than 0 or 1 means" has 'any other exit (127 in a project older than that script)'
check "no bash line reads the tree path off make's stdout" none "$(grep -n 'SK=\$(make' "$SKILL")"
check "the skill never names .skeleton/update" none "$(grep -n '\.skeleton/update' "$SKILL")"
check "a ledger group is asked about, from the sync's own refusal" has 'each group needs your say'
check "…with the French question and both answers" has '« Retirer ces fichiers que le squelette ne livre plus ? »'
check "…and keeping a group means the sync cannot proceed" has 'Garder pour l'"'"'instant'
check "the group is copied verbatim from the refusal's lines" has 'copied verbatim from the sync'"'"'s own refusal `<group>: <path>` lines'
check "…and matches the slug grammar" has '`[a-z0-9-]+`'
check "a seeded would-retire line is kept, not deleted" has '« conservé, à porter puis supprimer à la main »'
check "agent-lane points to its upgrade procedure" has 'docs/agent-loop.md` § Upgrading a synced project'
check "the command forms list the group flag" has '[--retire module-<slug>|<group>]…'
check "the safety sentence names the ledger group, after « Retirer »" has 'or a ledger group named by the sync'"'"'s own refusal, only after « Retirer »'
check "a preview's would-refuse lines go to the human, path by path" has 'A `would refuse: <path>` line'
check "--replace-owned is passed only on the human's « Remplacer le fichier »" \
    has 'Never pass `--replace-owned` without that answer.'
check "skeleton freshness is read off the remote, never off a cached ref" has 'merge-base --is-ancestor <that commit> HEAD'
check "…and git status is named only as what not to trust" has 'never read `git status`'
check "a shallow preview stops before any per-path question" has 'the preview says `the skeleton checkout is shallow`'
check "unknowable freshness asks the human to confirm" has 'freshness cannot be checked'
check "a cache tree's detached HEAD is by design, and its freshness is read with ls-remote origin HEAD" \
    has 'git -C "$SK" ls-remote origin HEAD'
check "questions are read as json" has '--format json'
check "the check reads the answers file" has 'check --answers "$A"'

echo "skeleton-sync: nothing written inside \$P or \$SK but by the sync"
check "no command line writes into \$P or \$SK" none "$(scan writes)"
check "the scratch dir and the answers file are defined outside both trees" none "$(scan scratch)"
check "every sync invocation passes --features-from" none "$(scan nofrom)"
check "the preview runs at step 7" eq "$(scan previewsync | sort -u)" "## 7. Preview — nothing written"
check "the one real sync runs at step 9" eq "$(scan realsync | sort -u)" "## 9. The real sync"
check "the steps run 1 to 10, in order" eq "$(scan steps)" "1 2 3 4 5 6 7 8 9 10"
check "consent (step 8) is explicit, and comes before the real sync" \
    grep -q '^## 8\. Explicit consent' "$SKILL"
# The detector itself catches a write it must catch, and lets a read through.
check "the write detector flags a copy into \$P" \
    test -n "$(printf '```bash\ncp x "$P/AGENTS.md"\n```\n' | SKILL_STDIN=1 scan writes)"
check "the write detector flags a redirection into \$SK" \
    test -n "$(printf '```bash\necho x > "$SK/a"\n```\n' | SKILL_STDIN=1 scan writes)"
check "the write detector flags a commit in \$P" \
    test -n "$(printf '```bash\ngit -C "$P" commit -m x\n```\n' | SKILL_STDIN=1 scan writes)"
check "the write detector lets a read of \$P through" \
    none "$(printf '```bash\ngit -C "$P" status --porcelain 2>/dev/null >&2\n```\n' | SKILL_STDIN=1 scan writes)"
check "the write detector flags make skeleton-update, which writes in \$P" \
    test -n "$(printf '```bash\nREF="$REF" make -C "$P" skeleton-update\n```\n' | SKILL_STDIN=1 scan writes)"
check "the write detector lets the first prepare form through (must remain allowed)" \
    none "$(printf '```bash\nREF= SKELETON_UPDATE_OUT="$OUT" make -s --no-print-directory -C "$P" skeleton-update-prepare\n```\n' | SKILL_STDIN=1 scan writes)"
check "the write detector lets the second prepare form through (must remain allowed)" \
    none "$(printf '```bash\nREF="$REF" SKELETON_UPDATE_OUT="$OUT" make -s --no-print-directory -C "$P" skeleton-update-prepare\n```\n' | SKILL_STDIN=1 scan writes)"
check "the scratch check flags an answers file inside \$P" \
    test -n "$(printf '```bash\nSCRATCH=/x\nA=$P/answers.json\n```\n' | SKILL_STDIN=1 scan scratch)"

echo "skeleton-sync: the French the human reads"
for s in '« Tout confirmer »' '« Revoir des modules »' '« Oui (recommandé) » then « Non »' \
         '« Non (recommandé) » then « Oui »' '« Appliquer »' '« Annuler »' \
         '« Retirer les fichiers »' '« Garder le module »' '« Le mettre de côté »' '« Remplacer le fichier »'; do
    check "option $s" has "$s"
done
for s in "C'est quoi :" 'Ce que ça installe :' 'Au quotidien :' 'Si vous dites non :' \
         'Coût :' 'Bénéfice :' 'Recommandé :' 'Nécessite le module' 'Aujourd'"'"'hui :' \
         'Réponse proposée :' 'Statut :'; do
    check "card label $s" has "$s"
done
for s in nouveau 'sens changé' inchangé; do
    check "status $s" has "\`$s\`"
done
check "at most 4 questions per AskUserQuestion call" has 'at most 4 questions per call'

echo "skeleton-sync: a long run is not cut by the Bash tool's default timeout"
check "the preview runs with timeout: 600000" has 'with the Bash tool'"'"'s `timeout: 600000` and tell the human the preview takes well under a minute on a fresh copy and can take longer on a mature project'
check "the real sync runs with timeout: 600000" has 'with the Bash tool'"'"'s `timeout: 600000` and tell the human the sync takes about two minutes'

echo "skeleton-sync: hygiene"
check "no other project's name in the skill" none "$(grep -niE 'v[e]la|st[e]ero' "$SKILL")"
check "no --no-verify" none "$(grep -n -- '--no-verify' "$SKILL")"

echo
echo "skeleton-sync: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
