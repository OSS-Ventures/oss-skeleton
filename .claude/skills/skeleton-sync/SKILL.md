---
name: skeleton-sync
description: Import oss-skeleton into a project, or update a project to the skeleton's latest, choosing which modules of the feature catalogue it takes. Shows every module's card in plain French on one review screen with its pre-filled answer, asks only about the modules the human wants to review, checks the selection's dependencies, previews exactly what the sync would write, withhold, retire and remove from settings, and runs the real sync only after the human's explicit consent. Use when the user types /skeleton-sync, or asks to import, port, sync or update the skeleton into a project, or to turn a skeleton module on or off. Never applies anything without consent. Attended sessions only — it waits on the human, so an unattended run (Maestro, CI, `claude -p`) never starts it.
---

# Skeleton sync

**Unattended run:** never started there; with no human to answer, stop and say it needs an attended session.

From a skeleton checkout, or from a session in the project itself, to a synced project, with the human choosing the modules. **Nothing is written inside the project or the skeleton checkout before step 9**, and step 9 is the sync itself, run only after the human said yes at step 8. Every earlier step reads, or writes to a scratch file outside both trees. One exception, outside the project: the per-machine skeleton cache that step 1's `make skeleton-update-prepare` fills.

`AGENTS.md` § Port the skeleton into a project and `docs/sync.md` own the rules of a sync (what it writes, refuses and never touches); this skill drives it and restates none of them. Where they disagree with this file, they win.

**Everything the human reads is plain French**: the review screen, every question, the preview summary, the consent question and the report. The cards come from the catalogue already written in French; show them as the CLI rendered them, never reworded.

## The seams this skill uses, and nothing else

- `.skeleton/features questions --project DIR --format json`
- `.skeleton/features check --answers A`
- every `features` call takes `--config P` (the project's `.skeleton/project.json`) and `--catalogue C` (default: beside the script, the skeleton's own)
- `make -s --no-print-directory -C <project> skeleton-update-prepare`, `SKELETON_UPDATE_OUT` and `REF` in its environment, never `REF` on make's command line: the project route of step 1 only
- `.skeleton/sync --preview --features-from A [--retire module-<slug>|<group>]… [--replace-owned] <project>` — writes nothing
- `.skeleton/sync --features-from A [--retire module-<slug>|<group>]… [--replace-owned] <project>` — the real sync

No other subcommand, no other flag: `--replace-owned` only on the human's explicit « Remplacer le fichier » for every path the preview would refuse (step 7). `apply` is the sync's business, not this skill's.

## Who does what

| Step | What | Writes |
| ---- | ---- | ------ |
| 1 | Locate the skeleton checkout and the project | nothing |
| 2 | Read the questions | nothing |
| 3 | One review screen | nothing |
| 4 | Ask about the modules to review | nothing |
| 5 | Write the answers | the scratch file only |
| 6 | Check the selection | nothing |
| 7 | Preview the sync | nothing (`--preview`) |
| 8 | Explicit consent | nothing |
| 9 | The real sync | the project, through the sync |
| 10 | Report | nothing |

## 1. Locate `$SK` and `$P`

```bash
TOP=$(git rev-parse --show-toplevel)          # the tree this session runs in
bash "$TOP/.github/scripts/is-skeleton" "$TOP"   # exit 0: a skeleton checkout; exit 1: a project
```

On any other exit (127 in a project older than that script): fall back to the skeleton route's « Où se trouve la copie du squelette ? », as when make has no such target.

Scratch space, defined before any route's first make call: the session scratchpad directory, or `mktemp -d` when there is none. **Never a path inside `$P` or `$SK`.**

```bash
SCRATCH=<the session scratchpad directory>    # or: SCRATCH=$(mktemp -d)
A=$SCRATCH/skeleton-sync-answers.json
OUT=$SCRATCH/skeleton-tree
```

**Exit 0, the skeleton route.** `$SK` is `$TOP`, the checkout this session runs in, and `$P` is the argument of `/skeleton-sync`, as an absolute path. With no argument, ask for it (« Quel projet synchroniser ? »). If the checkout lacks `.skeleton/features`, ask the human where the skeleton checkout is (« Où se trouve la copie du squelette ? ») — never clone one yourself.

```bash
SK=$TOP
P=$(cd "<project argument>" && pwd)          # the project, as an absolute path
test -x "$SK/.skeleton/features" && test -x "$SK/.skeleton/sync"
test "$SK" != "$P"
git -C "$P" status --porcelain                # must print nothing
```

- Pull the skeleton only if the human asks; say which commit `$SK` is on (`git -C "$SK" log -1 --oneline`).

**Exit 1, the project route.** `$P` is `$TOP`; an argument naming another tree is refused, and you say so. The skeleton comes from the per-machine cache, never from a clone of yours. `REF` goes through the environment, never on make's command line. First call with `REF` set empty: it refuses, and its `skeleton-update:` line names the commit the remote's default branch is on.

```bash
P=$TOP
git -C "$P" status --porcelain                # must print nothing
REF= SKELETON_UPDATE_OUT="$OUT" make -s --no-print-directory -C "$P" skeleton-update-prepare
```

Show that `skeleton-update:` line and ask « Synchroniser depuis ce commit du squelette ? », options « Oui » / « Un autre commit »; the latter asks for the 40-character SHA. Then, with `REF` set to the chosen SHA:

```bash
REF="$REF" SKELETON_UPDATE_OUT="$OUT" make -s --no-print-directory -C "$P" skeleton-update-prepare
```

Once that exits 0, read the tree path from the file, never from make's output:

```bash
SK=$(head -n 1 "$OUT")
```

- **Any refusal is shown as is and stops the run.**
- When make has no such target ("No rule to make target"), fall back to the skeleton route's « Où se trouve la copie du squelette ? ».
- This skill never clones, never names the script behind the target, and never runs `make skeleton-update`, which writes in `$P`.

**A dirty project stops here**: the sync refuses a dirty tree, and the preview would lie. Tell the human (« Le projet a des modifications non validées : validez-les ou mettez-les de côté, puis relancez. ») and stop. Never stash, commit or clean it yourself.

## 2. Read the questions

```bash
"$SK/.skeleton/features" questions --project "$P" --config "$P/.skeleton/project.json" --format json
```

For each module the JSON gives its slug, its rendered card, the pre-filled answer, the signal behind it, and its status: `nouveau` (no stored answer), `sens changé` (the stored `rev` is behind the catalogue's) or `inchangé`. A project with no `.skeleton/project.json` yet has every module `nouveau`. If the command fails, show its stderr to the human as is and stop.

## 3. One review screen

One message, every module, in catalogue order. For each, the card exactly as rendered — its labels are:

```
<name_fr>
C'est quoi : …
Ce que ça installe : …
Par exemple : …
Au quotidien : …
Si vous dites non : …
Coût : … · Bénéfice : …
Recommandé : oui|non, …
Nécessite le module …                 (only when it has a dependency)
Aujourd'hui : oui|non|inconnu (…)     (only with a pre-fill)
```

then two lines of your own:

```
Réponse proposée : Oui | Non
Statut : nouveau | sens changé | inchangé
```

Open the screen with one sentence saying the socle is always installed and is not asked, and close it with the count of modules per status. Then one `AskUserQuestion`, a single question (« Ces réponses vous conviennent-elles ? »), with two options:

- « Tout confirmer » — every proposed answer stands; go to step 5.
- « Revoir des modules » — go to step 4.

## 4. Ask about the modules to review

**The modules to review** are the ones the human names (in the free-text answer, or in a reply when asked « Lesquels voulez-vous revoir ? »); if they name none, the `nouveau` and `sens changé` ones. No other module is asked: its proposed answer stands.

`AskUserQuestion`, **at most 4 questions per call**, as many calls as needed. Each question:

- **question**: the card's `name_fr`, then its `C'est quoi` lead in one line — the full card was already on the review screen;
- **header**: the slug, cut to 12 characters;
- **options, the recommended one first**: « Oui (recommandé) » then « Non » for a module recommended on; « Non (recommandé) » then « Oui » for one recommended off. Each option's description is one short French line: what saying it changes in this project.
- single choice, never multi-select.

## 5. Write the answers

Write `$A` — every module, the proposed answer unless step 4 changed it:

```json
{"pipeline": true, "conventions": true, "agents-eval": false}
```

Shortened here: the real file holds one key per catalogue slug, a boolean each, and no `core`. If `features check` refuses the shape, its message names the expected one: follow it. The file is scratch: it never goes inside `$P` or `$SK`, and it is not committed anywhere.

## 6. Check the selection

```bash
"$SK/.skeleton/features" check --answers "$A" --config "$P/.skeleton/project.json"
```

- **Exit 0**: go to step 7.
- **A dependency refusal** names two modules (the catalogue declares none today; the form is « « A » nécessite « B », désactivé : activez B ou désactivez A. »). Show the message, then **re-ask only those two modules**, in one `AskUserQuestion` call, with step 4's format. Rewrite `$A`, check again. Never resolve it yourself by flipping an answer.
- **Any other refusal**: show it as is, and stop.

## 7. Preview — nothing written

Run it with the Bash tool's `timeout: 600000` and tell the human the preview takes well under a minute on a fresh copy and can take longer on a mature project: the default 2-minute timeout cuts a longer run short.

```bash
"$SK/.skeleton/sync" --preview --features-from "$A" "$P"
"$SK/.skeleton/sync" --preview --features-from "$A" --retire module-<slug> "$P"   # once consented, below
"$SK/.skeleton/sync" --preview --features-from "$A" --retire <group> "$P"         # once consented, below
"$SK/.skeleton/sync" --preview --features-from "$A" --replace-owned "$P"          # once consented, below
```

Summarise its output in French, under four headings, each with its list or « aucun » written out:

- **Fichiers écrits ou mis à jour**
- **Fichiers retenus** (modules désactivés : livrés mais pas chargés)
- **Fichiers retirés** (supprimés du projet)
- **Entrées retirées de `.claude/settings.json`**

Then anything the preview refused or warned about, verbatim.

**Turning a module off.** For every module answered « Non » whose active files are present in `$P`, the preview lists those files and asks for `--retire module-<slug>`. Show the files, and ask (one question per module, at most 4 per call): « Désactiver <name_fr> retire ces fichiers du projet. On continue ? », options « Retirer les fichiers » / « Garder le module ». « Garder le module » sets its answer back to on: rewrite `$A` and go back to step 6. « Retirer les fichiers » adds `--retire module-<slug>` to both the preview and the real sync; run the preview again with it. A retire may name an owner that was already off: a shared file leaves under its owner when its last reader goes off.

- **An edited active file** makes the sync refuse to turn its module off. Say which file, and offer only « Garder le module ». Never edit, move or delete the file yourself.
- **Seeded and merged files are never deleted**, and nothing here asks to: the only retire ever passed is `--retire module-<slug>`, only for a module the human turned off, only after « Retirer les fichiers », or a ledger group named by the sync's own refusal, only after « Retirer ».

**A file the skeleton no longer ships.** Independent of modules, a release that retires files names a group (`docs/sync.md` § Retiring a file the skeleton used to ship), and the preview refuses with "the skeleton retires files this project still holds, and each group needs your say" until `--retire <group>` is passed for every group whose path the project still holds. The group name is copied verbatim from the sync's own refusal `<group>: <path>` lines and matches `[a-z0-9-]+`; never typed from memory. The refusal gives no kind, so read each path's kind off the preview's `would retire: <path> (group g, <kind>; …)` line: a `seeded` path is never deleted, so in the summary it is « conservé, à porter puis supprimer à la main », not a deletion; for the `agent-lane` group point the human to `docs/agent-loop.md` § Upgrading a synced project. Show each group's name and its paths in plain French, and ask one question per group (at most 4 per call): « Retirer ces fichiers que le squelette ne livre plus ? », options « Retirer » / « Garder pour l'instant ». « Garder pour l'instant » means the sync cannot proceed: say so and stop, changing nothing. « Retirer » adds `--retire <group>` to both the preview and the real sync; run the preview again with it.

**The project's own file at a path the skeleton owns.** A `would refuse: <path>` line is a file of the project's that the real sync would refuse to overwrite, writing nothing. Before asking anything, the sync must have judged against the current skeleton: it matches against the history its checkout holds, so a stale or shallow checkout lists newer skeleton files as the project's own. Stop and tell the human, asking nothing per path, when:

- the preview says `the skeleton checkout is shallow`: clone the skeleton fully;
- `git -C <skeleton> ls-remote <its upstream remote> <its upstream branch>` names a commit that `git -C <skeleton> merge-base --is-ancestor <that commit> HEAD` does not confirm (absent locally, or not an ancestor): pull it — never read `git status`, whose remote ref is only as fresh as the last fetch;
- the checkout has no upstream, its HEAD is detached, or `ls-remote` fails: freshness cannot be checked, so ask the human to confirm the checkout is current before going on. **On the project route a detached HEAD is by design, not that case**: if `git -C "$SK" ls-remote origin HEAD` names a commit that `git -C "$SK" merge-base --is-ancestor <that commit> HEAD` does not confirm, stop before any per-path question: the tree is older than the remote's default branch. Restart step 1 with that commit if the human wants it.

Otherwise show every such path to the human, then ask, one question per path (at most 4 per call): « <path> est un fichier propre au projet, à un emplacement que le squelette possède. Que faire ? », options « Le mettre de côté » / « Remplacer le fichier ».

- **Any « Le mettre de côté »**: the human moves or renames that file, keeping what the project needs in a file of its own, and commits it — the sync refuses a dirty tree. Say so (« Déplacez ou renommez ce fichier, validez ce changement, puis relancez /skeleton-sync. ») and stop. Never move, rename, commit or delete it yourself.
- **« Remplacer le fichier » for every path**: add `--replace-owned` to both the preview and the real sync, and run the preview again with it; it then says `would replace the project's own: <path>` for each. Never pass `--replace-owned` without that answer.

## 8. Explicit consent

`AskUserQuestion`: « Appliquer cette synchronisation au projet ? », options « Appliquer » / « Annuler ». Only « Appliquer » goes on. « Annuler », silence or anything else ends the run with nothing applied — say so (« Rien n'a été appliqué. »). A consent given before the last preview does not count: if `$A`, the modules or groups retired or `--replace-owned` changed since, preview again and ask again.

## 9. The real sync

The exact arguments of the last preview, without `--preview`. Run it with the Bash tool's `timeout: 600000` and tell the human the sync takes about two minutes.

```bash
"$SK/.skeleton/sync" --features-from "$A" [--retire module-<slug>|<group>]… [--replace-owned] "$P"
```

If it refuses, show its output as is and stop: the sync writes nothing when it refuses. Never retry with other flags to get past a refusal.

## 10. Report

In French, short:

- the modules on and off, and which changed from before;
- what the sync wrote, withheld, retired and removed from settings — its own output, not the preview's — and every file of the project's it replaced or edit it put back, with the command it printed to see what was lost;
- anything the sync printed for the human to act on (a seeded file to compare by hand, a § Project field to fill), listed;
- the next step: « Relisez `git diff` dans le projet, puis validez sur une branche. » The skill never commits, branches or pushes in `$P`.

The scratch file stays in the scratchpad: it is outside both trees, and nothing commits it.
