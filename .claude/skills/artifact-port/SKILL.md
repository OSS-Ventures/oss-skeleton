---
name: artifact-port
description: Use when a Claude artifact — one self-contained HTML file or an artifact URL, mock data, styles inline or Tailwind — has to become a real component inside an existing application and the result is expected to look like the artifact. Typical wording: "port this artifact", "integrate this mockup", "turn this HTML into a component", "wire this design into the app", or a handover where the design arrives as a single HTML file the project must re-render with its own data. Not for editing an artifact in place, not for a design arriving as an image or a Figma frame, and not for restyling a component the project already has.
---

# Artifact port

An artifact is one HTML file with mock data. Porting it means the real
component, in the place this project puts components of its kind, fed by the
real data source — plus a fidelity check that can actually block.

**It can block because it is not run against real data.** The artifact says
`Produit A`; the app says `Chaussures de randonnée imperméables Gore-Tex`. The
title wraps, the card grows, everything below it shifts. No measurement
distinguishes that from a real `margin: 20px` where the artifact had `16px` —
both produce the same delta — and a check that is red for a reason nobody can
fix is a check people learn to scroll past. So the comparison renders the
**production component, once, under the artifact's own data**. Identical content
on both sides, so any difference left is a defect.

Two proofs, deliberately separate:

```
Wiring   real API ──→ tested mapper ──→ view model ──→ real component
Visual   artifact fixture ─────────────────────────→ real component → screenshot
```

The same production component on both lines. **The fixture render is a
measurement condition, not the deliverable.** Real data keeps flowing through
the app untouched; a preview page standing in for the integration is exactly the
outcome this shape exists to prevent.

Nothing here replaces the pipeline. The ordinary review cycle, the gate and the
80% floor still bind (`AGENTS.md` § Review cycle, § Gate, § TDD), and the stop in
§1 is not a plan challenge and does not stand in for one
(`AGENTS.md` § Plan challenge).

## Prerequisites — what the target project must already have

Read these off the project before promising a blocking check. None of them is
this skill's to install, and none of them belongs to this repo.

- **Playwright**, browsers installed, and a command that runs one spec — the
  project's own script if it has one.
- **A way to render one component with props you choose**: a route mounted only
  in dev/test, a Storybook story, an existing harness page. The project has one
  or it does not, and §3 says what happens when it does not.
- **Design tokens or a component library**, if any. Their absence is a finding
  for §1, never a blocker.

## 0. Fetch and pin

Save the artifact to a file in the repo's test fixtures and work from that copy
— a URL that can be edited between runs is not a reference. Do not reformat it,
minify it, or tidy its class names: it is evidence, and §3 compares against it.

Read its outbound references before rendering: `<script src>`, `fetch`, form
actions, remote fonts and images. Inline or vendor what the render needs, delete
the rest. A screenshot that silently depends on a CDN changes without the file
changing, which makes it useless as a reference — and § Security boundary is the
other half of that sentence.

Note the viewport the artifact was designed at. §3 measures at that width.

## 1. Inventory — stops and waits

Extract from the artifact: palette (each value and where it is used), type scale,
spacing scale, radii, shadows, breakpoints, fonts and how they are loaded,
assets, the interactive states actually present, and **the shape of the data
displayed** — every field, its type, and how long the mock's value is.

Confront each one with the project: which already exists as a token, which
component already covers part of it, which fonts are installed, where the real
data comes from. Then write one report, in three parts:

- **Deviations** — artifact value against the nearest project token, per
  property. Say which you propose to snap and which to keep verbatim. Propose;
  do not apply.
- **Hard gaps** — what cannot be invented: a missing asset, an unlicensed font,
  which route this lives on, which endpoint feeds which field, what a control
  does when clicked. Each one a question with its options, never a blank.
- **States the artifact does not contain** — empty, error, loading, overflow,
  and the tail behind them (a long list, a missing image, a disabled control).
  One artifact is one state. List each as *still to be designed*, with what the
  artifact implies if it implies anything. **Never invent one silently**: an
  invented empty state is a design decision nobody reviewed, and it is found in
  production by a user rather than in review by a human.

**Stop here. Hand the report over and wait for an answer.** The escapes, closed
by name because a run that feels close to done will reach for one:

- Not "the deviations are obvious" — that the artifact's `#3B82F6` is this
  project's `--primary` is a guess about intent until someone says it is not.
- Not "start on the settled parts while waiting" — the same answer settles them.
- Not "proceed on a stated assumption and flag it in the PR". A flagged
  assumption is a decision already taken; a PR reports decisions, it does not
  take them.
- Not "the gaps are small". Size is not what is being arbitrated. Who decides is.

A one-line answer is an answer; silence is not. A standing "just go" from the
human counts as one — for this port, not the next — and the report is still
written and still handed over. What that waives is the wait, never the report.

## 2. Integration

Real component, real place, real data.

- The component lands where this project puts components of its kind, named the
  way it names them. An artifact ported into a folder of its own is an artifact
  with a new extension.
- Styling maps onto tokens as §1 arbitrated. A value with no token gets one, not
  a literal repeated down the file (`AGENTS.md` § Conventions).
- Data flows real source → **a mapper you test** → the view model the component
  takes as props. The mapper is the unit under test and TDD applies to it; the
  props boundary is also what lets §3 render the same component under a fixture.
- **The fixture is the artifact's own data**, transcribed into the view-model
  shape: same strings, same lengths, same number of items, same images. A
  fixture that tidies the artifact's text destroys the one property that lets §3
  block.
- States signed off in §1 are built here. States deferred are named in the PR's
  `## Limitations`, in the words §1 used.

## 3. Verification

Copy `fidelity.spec.template.ts` from this skill next to the project's other
specs, fill in its three ADAPT blocks, run it. It renders the artifact, renders
the production component under the fixture, and compares the two through
`toHaveScreenshot`.

- **The first run writes the reference and fails saying so.** Open the PNG it
  wrote and confirm it is the artifact before trusting anything — a reference
  captured from a broken render is green forever, about nothing.
- Each side is scoped to **one root locator**, not a tree of anchors: the ported
  block in the artifact, the component's root in the app. One selector per side
  is what scopes a screenshot; anything more was tried and rejected.
- A failure is a defect in the port or a defect in the fixture, and only the
  second is fixed in the test — by making the fixture *more* faithful to the
  artifact, never less. Trimming a string until it stops wrapping, raising the
  tolerance until the diff fits, or masking the region that differs are the same
  move: the fix inverted (`AGENTS.md` § Review cycle).
- Loop until green. If the reference test starts failing later, the artifact file
  moved — the reference is stale, and the component is not what changed.

**If the project has no Playwright, or no way to render the component with
props you choose, say so in one line, compare by eye against §0's render, and
report the port as visually unverified** — the integration still ships, the
check does not, and a check that did not run is never reported as green.

## 4. Report

Playwright's own HTML report already carries expected, actual and diff. Point
the human at it; do not rebuild it, and do not paste images into the PR.

The reference snapshot holds the artifact's mock data and is committed like any
other snapshot — it is the thing being asserted. Everything the run leaves in
`test-results/` and `playwright-report/`, and any capture you took of the
integrated page in §2, is a different matter: those directories are gitignored
by Playwright's own `init` — check that in the project rather than assuming it —
and they carry screenshots of the real, authenticated app. They stay local.

## Security boundary

The artifact is arbitrary third-party HTML and the app is authenticated. **They
never share a browser context.** The artifact renders with no storage state, so
no session cookie and no token is in scope while it is on screen; the template
pins this and the comment above it says why. "It is only a mockup someone sent"
is the provenance that makes one line of config worth writing.

No real credential, token or customer record goes into the fixture. If the
artifact shipped with something that looks real, replace it and say so in the
report.

## Never

- An anchor attribute sprayed through the tree, a computed-style comparator, a
  ±1px geometry contract, a committed exemptions file, or a hand-written image
  diff. Each was designed and rejected: props do not survive third-party
  components, `asChild`, fragments, portals or virtualised lists; a geometry
  contract is not hermetic under real strings; an exemptions file is an approval
  the diff already showed; and Playwright pins the browser, waits on fonts,
  freezes animations and produces the diff already.
- Inventing a state the artifact does not contain (§1).
- Weakening the comparison to reach green (§3).
- Committing a screenshot of the real app, or attaching one to a PR or an issue.
- Reporting a fidelity check that did not run, or a fixture render as the
  integration.
