# A plain French recap replaces the bilingual body

Issue and pull request bodies were written twice, in English and then in
French, the French a full translation under a `## 🇫🇷 Français` heading. The
bodies were for agents as much as for people, and a human deciding whether to
merge, or what to do next, had to read a long technical text twice over to
find the one line they owed an answer to.

## What was decided

Every issue and pull request body opens with `## Récap en français`: a few
one-line bullets under fixed labels, in plain words, then all the detail in
English only. A pull request keeps `## Next steps`, `## What you need to know`
and `## Limitations`, with "None" written out. Anything a human must act on,
and any residual risk that matters, also appears under « À savoir », so the
recap alone is enough to decide. The rule is `pr-body-recap-three-sections`;
the old `pr-body-bilingual-three-sections` is retired.

The grammar is checked, not left to prose: `.github/scripts/recap.py` is its
one validator, called by `spec-check` (refusals `recap-missing` and
`recap-malformed`), by `/specify` on every body before it files anything, and
by the agents-eval grader `file_recap`. It mirrors Maestro's own
`run.CheckRecapSection`, so the two grammars change together; the epic's lot
lines are this repository's extension. "Plain" is checked only as no heading
line and no backtick: a regex for paths or function names would refuse
legitimate sentences, and the recap's audience is checked by the filed
auditor, which reads it against the English detail.

## What happens to the bodies already written

A body that carries a `## 🇫🇷 Français` heading was accepted with a warning,
`recap-legacy`, and never rewritten in bulk: rewriting every open issue
would spend a run on each and change what a human already authorised with
`maestro:go`. That tolerance is retired (#390), after each downstream project
listed its open issues for the old heading and found none: such a body is now
`recap-missing` everywhere.

## What it costs

The French reader loses the full translation: the detail is English only. The
recap is the trade — a short text a human can act on, rather than a long one
they had to read twice. The agents-eval scenario that graded the bilingual
body is replaced by `pr-body-recap`, which starts a new series: its cells are
not compared with the old ones.
