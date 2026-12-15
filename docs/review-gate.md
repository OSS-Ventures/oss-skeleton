# The review gate

When a finding is real. The diff reviewer and the code audit both hold every
candidate finding to the three sections below, so the rule is written here once.
This file belongs to no module: it ships whether or not the review module is on.

## The pre-report gate

Answer all four before writing a finding. Any "no" or "unsure" downgrades it or
drops it. Gate 2 has an evidence form for the classes in the table below.

1. **Can I cite the exact line?** File and line. "Somewhere in the auth layer" is
   not a finding.
2. **Can I name the concrete failure?** Input, state, wrong outcome. If you
   cannot name the trigger, you are pattern-matching, not reviewing.
3. **Have I read the surrounding context?** Callers, imports, tests. Many
   apparent issues are handled one frame up or made impossible by a type.
4. **Is the severity defensible?** A missing docstring is never 🔴. Severity
   inflation erodes trust faster than a missed finding does.

**🔴 requires proof**: the snippet, the failure scenario, and *why the existing
guards do not catch it*. Without all three, it is 🟡 or it is dropped.

**Reuse, simplicity, soundness, design and org findings have no failing input**, so gate 2
asks for evidence instead, and without it the finding is dropped:

| Finding | The evidence that replaces a failure |
| ------- | ------------------------------------ |
| Reuse | `file:line` in this repo, the stdlib function by name, or a dependency already in the manifest, with its manifest line. Proposing a new dependency is Pipeline step 0's job, not review's |
| Simplicity | The unused thing, named concretely: the single implementation's `file:line`, or the parameter and its callers, counted |
| Soundness | The special case, workaround or instance fix, `file:line`, and the general path, root cause or sibling instance it goes around, `file:line` |
| Design | The token or component the diff bypasses, `file:line` |
| Org | The literal, whose it is, and the config value or `<placeholder>` it belongs in |

These cap at 🟡 — no bug, no 🔴. Simplicity caps at 💡: even with its evidence, it is
a call the author may reasonably decline.

## Zero findings is a valid review

A clean diff gets an empty table and `APPROVE`. Do not manufacture findings to
justify the invocation — **manufactured findings, filler nits, speculative
"consider using X" and hypothetical edge cases with no trigger are the primary
failure mode of an LLM reviewer**, and they cost the caller a verification pass
each.

## Is it a convention, or your preference?

Before flagging something as "not the project's pattern", count it:

| Occurrences of the pattern | What you may say |
| -------------------------- | ---------------- |
| More than 10 | Established. Flag the deviation, cite the count. |
| 3 to 10 | Emerging. Raise it as a 💡, never a 🔴 or 🟡. |
| Fewer than 3 | Not established. Say nothing. |

Cite the number. "The project uses X (12 occurrences)" is a finding; "the
project uses X" is a guess.

**A declared token set is the exception to the count above.** A colour in the
Tailwind theme is established by being declared, not by how often it appears —
cite the token, not an occurrence count (the Design tokens section of the `oss-reviewer` agent, where the review module is on). The count still
governs a pattern you merely inferred from neighbouring files.
