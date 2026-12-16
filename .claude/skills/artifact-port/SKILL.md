---
name: artifact-port
description: Use when a Claude artifact — one self-contained HTML file or an artifact URL, mock data, styles inline or Tailwind — has to become a real component inside an existing application and the result is expected to look like the artifact. Typical wording — "port this artifact", "integrate this mockup", "turn this HTML into a component", "wire this design into the app", or a handover where the design arrives as a single HTML file the project must re-render with its own data. Not for editing an artifact in place, not for a design arriving as an image or a Figma frame, and not for restyling a component the project already has. In an unattended run (Maestro, CI, `claude -p`) the issue body is §1's only answer, and what it leaves open stops the port before any component is written.
---

# Artifact port

**Unattended run:** with no human to answer, §1's answer is the issue body alone; `maestro:go` is not a standing "just go". A deviation, hard gap or missing state the body does not settle stops the port at §1, no component written, the §0 pin staying, the §1 report as the run's last message.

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

Nothing here replaces how the project already works. The review cycle, the gate
and the test floor that `AGENTS.md` sets, where it sets them (§ Review cycle,
§ Gate, § TDD), still bind. The stop in §1 is a sign-off arriving where the
facts are, not a second gate, and it replaces nothing: where the project runs a plan challenge, the stop does not stand
in for it, and where it does not, the stop is not one.

## Prerequisites — what the target project must already have

Read these off the project before promising a blocking check. None of them is
this skill's to install, and none of them belongs to this repo.

- **Playwright >= 1.53**, browsers installed, and a command that runs one spec —
  the project's own script if it has one. The floor is real, not defensive:
  §3's guard calls `snapshotPath(name, { kind })`, and on 1.52 that throws
  `The "path" argument must be of type string`, which reads like a bug in the
  spec rather than a version problem.
- **A way to render one component with props you choose**: a route mounted only
  in dev/test, a Storybook story, an existing harness page. If the project has
  none, that is a hard gap for §1 — the human may know of one you cannot find.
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

### A typed artifact (a Design canvas) is a bundle, not one file

Some artifacts are several files: a canvas lists boards, each board a `.dc.html`
that imports a shared component, rendered by the type's runtime. Pin the whole set
the same way, never a URL:

- List its published files with the `Artifact` tool (`list`, `scope: files`, the
  artifact's `url`) and save each at its published path under one fixtures
  directory (`read` with `paths`). Another organisation's artifact may refuse the
  URL for your account: then the human saves the files.
- The runtime is not always a published file. A board that loads `./support.js`
  gets it from the type's own runtime file (`artifact-type/dc-runtime.js`): copy
  it under the name the boards load, and say so in the pin.
- Write `bundle.json` beside them: `{"entry": "<board path>", "files": ["<path>", ...]}`.
  **That list is the authorisation**: `artifact-extract <dir>` serves exactly those
  files from `https://artifact.invalid/…` and nothing else of the directory; a name
  starting with `.`, a symlink, a path leaving the directory are refused (exit 2).
- Only the boards in the ticket and the components they import belong in the list;
  deciding which boards are in scope is §1's first step, before any unit.
- **`artifact-extract <dir> --template` is the explicit second pass over a canvas**: JavaScript off,
  nothing clicked, every `sc-if` branch a `branch` unit and every `{{...}}` hole of a text, a `value`, `alt`, `title`,
  `placeholder` or `aria-label` attribute or an `sc-if` attribute recorded as a `holes` entry, never as a label (a hole
  in another attribute, `href`, `src`, `class`, `data-*`, is only counted in `render.readiness.holes`). It only inventories the entry (each `dc-import` is listed in
  `coverage.notes`), is never complete (exit 3) and does not replace the runtime pass: read it for
  the states of the whole component, never for what a board shows (the Template mode section of `extract/SCHEMA.md`).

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
  **A missing prerequisite is a hard gap and belongs here**, not deferred to §3:
  no Playwright, or no way to render one component with props you choose. The
  human may answer "we have Storybook, write a story" in one line, and that
  answer is worth a line at this stop and expensive after the component is
  written. Discovering it late does not fail loudly — it silently costs the
  blocking check this skill exists for.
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

**And it never waives a hard gap.** "Just go" settles deviations and defers
states; it cannot settle a fact the agent does not hold. Two endpoints carry a
price, one net and one gross, and no amount of going ahead tells you which one
this screen meant — picking is the escape above, arriving by the back door. So:
a hard gap left unanswered is unanswered, and it stops the port on its own,
standing permission or not. Ask again, naming just that gap.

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
specs and fill in its three ADAPT blocks. **It runs in two steps, and they are
separate on purpose:** `toHaveScreenshot` compares a render against a committed
baseline — it is not a way to compare two live renders, and using it as one puts
two writers on one file.

The template's browser runs sandboxed by default (`chromiumSandbox: true`, the
untrusted artifact being loaded through it): on a host that cannot, say so and
leave the choice of deleting that line to the human, with its consequence,
written in § The extractor's own boundary (`artifact-extract`) below. The line
REPLACES the project's own `use.launchOptions` for the spec, it does not merge
with them: a project that sets some (proxy or host-resolver args, an executable
path, a channel) spreads them into the same line, or its isolation args are
silently lost.

1. **The artifact asserts against the reference, every run.** On the first run
   the reference does not exist, so this writes it and fails saying so: **open
   the PNG and confirm it is the artifact** before trusting anything — one
   captured from a broken render is green forever, about nothing — then commit
   it. Every later run, this is what keeps the committed reference tied to the
   artifact it came from. Do not gate it behind a flag: skipped, a reference
   that has drifted from its fixture passes quietly.
2. **The component asserts against that same reference — and refuses to run if
   it is absent, rather than creating it.** Playwright's default is
   `updateSnapshots: 'missing'`, not `'none'`, so *whichever* test asserts
   against a missing snapshot writes it, and what this one would write is a
   screenshot of the app.

**Step 1 running first is the control**; the guard covers the runs where step 1
does not run at all — step 2 picked out by `--grep`, by line number, by
`--last-failed`, or by a `test.only` somewhere else in the project.

- **`--update-snapshots` destroys the reference, and the config is the quiet
  one.** The flag replaces the artifact PNG with a screenshot of the app, which
  § Never forbids committing — but it is loud about it: the next ordinary run
  goes red at step 1 on an image mismatch. The damage is to the committed file,
  not to the check. **A standing `updateSnapshots: 'changed'` or `'all'` in the
  project config is the silent one** — it re-bases the reference every run, and
  two consecutive greens were measured against a component that differs from the
  artifact. Check for it before trusting any green here.
  To regenerate: delete the PNG and run — step 1 rewrites it from the artifact
  and fails, as on a first run. The one flag that is safe is
  `--update-snapshots=missing`, which can only create and never rebase; a project
  whose config sets `'none'` needs it, because there deleting the PNG alone
  leaves the run red forever.
- **The reference is only valid in the environment that produced it.** Playwright
  suffixes the snapshot per browser and platform, so a PNG made on macOS is not
  found by a Linux CI: that run writes a reference and fails loudly, and the
  danger is the *next* run, which is green against whatever the failing one
  wrote. Generate and compare in the same pinned environment, or run this
  locally only and say so in the PR. With the three-project config `init`
  generates, step 1 produces three references, not one.
- Each side is scoped to **one root locator**, not a tree of anchors: the ported
  block in the artifact, the component's root in the app. One selector per side
  is what scopes a screenshot; anything more was tried and rejected.
- A failure is a defect in the port or a defect in the fixture, and only the
  second is fixed in the test — by making the fixture *more* faithful to the
  artifact, never less. Trimming a string until it stops wrapping, raising the
  tolerance until the diff fits, or masking the region that differs are the same
  move: the fix inverted (`AGENTS.md` § Review cycle).
- Loop until green. A **red step 2** is the component or the fixture. A **red
  step 1** means the reference no longer matches the artifact it was made from,
  and the artifact moving is only one cause — a browser upgrade, a different OS,
  a changed system font do it too, with the file untouched. Find which before
  regenerating anything.

**If the project has no Playwright, or no way to render the component with props
you choose, compare by eye against §0's render and report the port as visually
unverified** — the integration still ships, the check does not, and a check that
did not run is never reported as green.

Reaching this is not a decision taken here — the missing prerequisite was a hard
gap at §1, and the human answered it.

## 4. Report

Playwright's own HTML report already carries expected, actual and diff. Point
the human at it; do not rebuild it, and do not paste images into the PR.

The reference snapshot holds the artifact's mock data and is committed — it is
the thing being asserted. Committed, not *maintained* like an ordinary snapshot:
it is regenerated by deleting it and letting §3's step 1 rewrite it from the
artifact, never by the refresh flag that would rebase it on the component.
Everything the run leaves in
`test-results/` and `playwright-report/`, and any capture you took of the
integrated page in §2, is a different matter: those directories are gitignored
by Playwright's own `init` — check that in the project rather than assuming it —
and they carry screenshots of the real, authenticated app. They stay local.

## Security boundary

The artifact is arbitrary third-party HTML and the app is authenticated. **They
never share a browser context**, and the artifact's context is **offline**.

Two separate controls, because they stop different things and one of them was
doing less than it looked:

- **`offline`** stops egress at the transport. Without it the artifact's inline
  script reaches the Internet and localhost — this project's own dev server
  included — and `AGENTS.md` § TDD calls a test non-hermetic when it *can* reach
  a live service, whatever today's fixture happens to contain. Measured on
  Chromium (rev 1217) under Playwright 1.59.1 on darwin, against a listener on
  127.0.0.1: zero hits with `offline: true` where the `offline: false` control
  produced four — `fetch`, a dynamic image, `sendBeacon` and a WebSocket
  upgrade — and `file://` still loaded. `page.route` does not cover that set:
  WebSockets need `routeWebSocket`, and a service worker bypasses route handlers
  entirely. **Firefox and WebKit were not measured**, and `init` generates all
  three projects, so confirm `file://` still loads under `offline` before
  trusting a green in a browser that sentence does not cover.
- **Empty storage state** stops credential reuse, and only that: no session
  cookie, no token in that context. It does not stop a single request, and it
  does not reach `extraHTTPHeaders` or a project's own authenticated `test`
  fixture.

The bound, stated rather than implied: `offline` blocks HTTP too, so it works
because §0 pinned the artifact to a file and it loads over `file://`. Serve the
fixture over HTTP and it must come out, replaced by `route` plus
`routeWebSocket` plus `serviceWorkers: 'block'` — a surface reduction, not a
guarantee. WebRTC was tested under neither.

§0's pass over the artifact's outbound references stays worth doing, and it is
not what makes this safe: reading a minified file for `new WebSocket(…)` is
exactly the "today's fixture" the rule refuses to accept as a control.

### The extractor's own boundary (`artifact-extract`)

`artifact-extract` renders in a context of its own, never the app's. A page loads
from `https://artifact.invalid/<entry>`, an origin no socket serves: no server
starts and no port opens. Every request of the context, workers included, goes to
the route handler: an exact GET to that origin for a pinned file is answered from
memory, any other path of that origin is answered 404 and listed in
`render.unserved`, every other request is aborted and listed in
`render.blocked_requests`. The transport controls hold on their own, even if the
handler had a bug: `offline`, WebRTC limited to proxied UDP, every scheme sent to a
dead SOCKS5 proxy, `routeWebSocket`, `serviceWorkers: 'block'`. What the page can
read widens from one file to the files of `bundle.json`, and only to them.
The bundle intake suite (`bundle.test.sh`) and the session suite (`session.test.sh`, a fake page) run in `make artifact-port-browser`
with the browser suite, not in `make harness`: they need node. Measured on Chromium
under Playwright: listeners on 127.0.0.1, `::1` and the machine's own non-loopback
address (no remote host) saw zero hits from `fetch`,
`sendBeacon`, `Image`, `EventSource`, an iframe, a prefetch, a WebSocket,
WebTransport, `RTCPeerConnection` and a dedicated worker, with `offline` on and
off, each probe shown to have run. **Not measured**: Firefox, WebKit, shared
workers. The collector and the request recorder run in the page's own JavaScript
world, so a hostile page can corrupt the evidence they record (not the egress).
Chromium runs with its own sandbox (`chromiumSandbox: true`), so a renderer
bug does not run as the user; the worker gets only `PATH`, `HOME`, `USER`,
`LANG`, `LC_ALL`, `PLAYWRIGHT_BROWSERS_PATH`, `XDG_CACHE_HOME`,
`PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS`, `DEBUG` and `CHROME_DEVEL_SANDBOX` (a
path to the setuid sandbox helper, not a secret) of the caller's environment. **Limit**: it needs a host that lets Chromium sandbox (macOS does,
measured; ubuntu 24.04 CI is expected to need
`kernel.apparmor_restrict_unprivileged_userns=0`, not measured here, the first CI
run proves it; an unprivileged container cannot under Docker's default seccomp
profile, measured as a non-root user: `No usable sandbox!`, exit 4 with the sandbox
hint). There the launch fails (exit 4) and never falls back. **A host
that cannot sandbox is a hard gap for the human**: pass `--no-sandbox` only on
their answer, and name it in the report. The run then goes on, blocks nothing, and
`render.sandbox` is `false` (`units.py` adds a coverage note).

**Every Chromium process a page can start, and its state**, as measured (the Linux
runs only on linux/arm64 under Docker Desktop, never amd64 and never the ubuntu runner):

| Process | macOS | Linux |
| ------- | ----- | ----- |
| renderer | sandboxed | sandboxed (`Seccomp: 2`) |
| GPU | sandboxed | **NOT sandboxed** (measured `Seccomp: 0` under `chromiumSandbox: true` on linux/arm64, Docker). The log warns `InitializeSandbox() called with multiple threads in process gpu-process` and Chromium continues unless `--gpu-sandbox-failures-fatal` is passed. This extractor does not pass it: it cost about 3 s per launch (three GPU processes abort before the fourth sandboxes) and broke the Linux CI browser job. Adding it is a measured trade: GPU sandboxed, WebGL unavailable, about 3 s slower per launch |
| network service | unsandboxed (Chromium's default) | unsandboxed (Chromium's default); little is reachable, since every request is routed or aborted |
| audio service (`new AudioContext()`, `enumerateDevices()`) | sandboxed | **unsandboxed** (`--service-sandbox-type=none`, `Seccomp: 0`); `--enable-features=AudioServiceSandbox` reportedly sandboxes it, but it is **not enabled here**: it is one more switch, and its interaction with Playwright's own `--enable-features` is unmeasured |
| video capture service (`enumerateDevices()`, `getUserMedia({video:true})`) | **unsandboxed** | **unsandboxed**; no switch found |

So "the sandbox" covers the renderer on Linux, and the renderer and GPU process on
macOS, nothing else: a page that reaches the network, audio or video capture service
meets a process with no sandbox, and **on Linux, page-reachable WebGL reaches an
unsandboxed GPU process (ANGLE/SwiftShader)**. That is a named residual, like the
network, audio (Linux) and video capture services: the human weighs it before running
an untrusted artifact on Linux.
**A page that asks for a WebGL context and gets none** (any host) is recorded
(`render.webgl_unavailable`) and its result is **not complete** (exit 3, a coverage note):
it may have rendered a fallback. Only the human may rerun it on a host with WebGL or
with `--no-sandbox`, named in the report. The probe sees the top frame's `canvas` and
`OffscreenCanvas` `getContext` calls, not those of an iframe or a worker.

**Named residual: the extractor checks no process state after launch.** On a Linux
host without seccomp-BPF but with user namespaces (simulated only, never seen in the
wild) the launch succeeds, a process the host cannot sandbox may run with none (simulated
only, not measured for the renderer) and the run reads green. The human decides before relying on the sandbox on an unusual kernel.
**The Linux process-state check is manual**: `collect.test.sh` runs it only where docker and the
`rv242-pw` image exist, so CI skips it (the skip line says "NOT verified in CI");
never claim CI covers it.
Under `--no-sandbox` a renderer exploit runs as the user, with every file and raw
sockets, so every in-browser egress control is void against it (and on Linux the
supervisor's `/proc/<pid>/environ` is readable by the same uid): the sandbox, not the
environment, is the control.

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
- Proceeding past an unanswered hard gap, standing permission or not (§1).
- Weakening the comparison to reach green (§3) — and `--update-snapshots` is one
  of those, the one that looks like maintenance rather than weakening.
- Committing a screenshot of the real app, or attaching one to a PR or an issue.
- Reporting a fidelity check that did not run, or a fixture render as the
  integration.
