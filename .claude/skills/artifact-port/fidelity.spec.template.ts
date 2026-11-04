/**
 * Fidelity check — the artifact against the production component, under the
 * artifact's own data.
 *
 * Dropped into the target project by the `artifact-port` skill. Fill in the
 * three ADAPT blocks, delete what the project does not need, and delete this
 * paragraph. It is a template: leaving a placeholder in it is how a spec ends
 * up green about nothing.
 *
 * Why both renders use the same data: under real data a longer string wraps and
 * shifts everything below it, which no measurement can tell apart from a real
 * spacing defect. Same content on both sides, so any pixel left over is a
 * defect and this spec is allowed to block. See the skill's opening section.
 *
 * TWO TESTS, in this order, every run. `toHaveScreenshot` compares a render
 * against a stored baseline; it is not a way to compare two live renders, so
 * the two tests share one reference file and the order is load-bearing.
 *
 *   1. The artifact renders and asserts against the reference. On the first run
 *      the reference does not exist, so this writes it and fails saying so:
 *      open the PNG, confirm it really is the artifact — one captured from a
 *      broken render is green forever, about nothing — then commit it. On every
 *      later run this is what proves the committed reference still matches the
 *      artifact it came from.
 *   2. The component asserts against that same reference — and refuses to run
 *      if it is absent, rather than creating it. Playwright's default is
 *      `updateSnapshots: 'missing'`, not `'none'`, so *whichever* test asserts
 *      against a missing snapshot writes it.
 *
 * Step 1 running first is the control. The guard is for when it does not run:
 * step 2 selected on its own by `--grep`, by line number, by `--last-failed`,
 * or by a `test.only` elsewhere in the project. Measured: with the reference
 * deleted and `--grep` naming step 2, the guard fails with its message; with
 * both tests running, step 1 writes the artifact and the guard passes.
 *
 * `--update-snapshots` is not a way to refresh this reference: it replaces the
 * artifact with a screenshot of the app, which § Never forbids committing. It
 * is loud about it — the next ordinary run goes red at step 1, on an image
 * mismatch — so the damage is to the committed PNG, not to the check. To
 * regenerate, delete the PNG and run: step 1 rewrites it from the artifact.
 * The one safe form is `--update-snapshots=missing`, which can only create and
 * never rebase; a project whose config sets `updateSnapshots: 'none'` needs it,
 * because there deleting the PNG alone leaves the run red forever.
 *
 * The silent case is the config, not the flag. A standing
 * `updateSnapshots: 'changed'` or `'all'` re-bases the reference on every run:
 * measured, two consecutive green runs with a component that differs from the
 * artifact. Check for it before trusting any green here.
 *
 * The reference is only valid in the environment that produced it. Playwright
 * suffixes the file per browser and platform, so a PNG generated on macOS is
 * not found by a Linux CI: that run writes one and fails loudly, and the danger
 * is the run after it, which is green against whatever the failing one wrote.
 * Generate and compare in the same pinned environment, or run this spec locally
 * only and say so.
 *
 * Requires Playwright >= 1.53: step 2's guard calls `snapshotPath(name, { kind })`,
 * and that overload does not exist before it. Measured: on 1.52.0 step 2 dies
 * with `The "path" argument must be of type string. Received an instance of
 * Object`, which reads like a bug in this spec. 1.53.0 and later are fine.
 *
 * JavaScript project: rename to `.spec.js`, delete `type Page` and
 * `type Locator` from the `@playwright/test` import, and delete the three
 * annotations on `settle` (`page: Page`, `root: Locator`, `: Promise<void>`).
 * Those five are the only TypeScript here. Delete the whole specifier, not the
 * `type` keyword in front of it — `import { …, Page, Locator }` is a valid
 * import of two exports that do not exist, and it fails at collection with
 * `No tests found` rather than pointing at this line.
 */
// Named imports, not default ones: the Node type declarations use `export =`,
// so `import fs from 'node:fs'` needs `esModuleInterop` and fails type-checking
// in a project that has it off. This form needs nothing from the target's
// compiler settings.
import { existsSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { expect, test, type Page, type Locator } from '@playwright/test';

/* ---- ADAPT 1: the two renders ------------------------------------------- */

/** The pinned copy from phase 0, committed with this spec. Resolved from this
 *  file's own location, never an absolute path: the spec is committed, so a
 *  path from your machine is a spec that fails in CI and in every other
 *  checkout, for a reason that has nothing to do with fidelity.
 *  `test.info().file` works under both CJS and ESM, unlike `__dirname` and
 *  `import.meta.url`, which each work under only one.
 *
 *  **It has to stay a function.** `test.info()` throws outside a running test,
 *  so hoisting this to a module-level constant fails at collection with
 *  `No tests found` — taking the whole file, not just this line. */
const ARTIFACT_FIXTURE = './fixtures/artifact.html';
const artifactUrl = () =>
  pathToFileURL(resolve(dirname(test.info().file), ARTIFACT_FIXTURE)).href;

/** Route, story or harness page that renders the production component with the
 *  artifact fixture as props. The project provides this; the skill does not. */
const HARNESS = 'http://localhost:3000/__fidelity/product-card';

/** One root per side, not a tree of anchors: the block being ported in the
 *  artifact, and that component's root in the app. */
const ARTIFACT_ROOT = '#product-card';
const COMPONENT_ROOT = '[data-testid="product-card"]';

/** Both steps name the same file on purpose — step 1 writes it, step 2 asserts
 *  against it. The default snapshot path keys on this argument, not on the test
 *  title. Confirm that against the Playwright version this project pins. */
const REFERENCE = 'product-card.png';

/* ---- ADAPT 2: the measurement conditions -------------------------------- */

/** The width the artifact was designed at (phase 0). `test.use` at file level
 *  applies to every describe in the file. **A second breakpoint therefore needs
 *  its own `test.use({ viewport })` inside its own describe** — add one without
 *  it and that block still renders at the width below, so it passes without
 *  ever exercising the breakpoint it claims to cover. Each block also needs its
 *  own REFERENCE name and its own copy of the baseline describe. */
test.use({ viewport: { width: 1280, height: 900 } });

/** The artifact is untrusted HTML, so its browser keeps Chromium's sandbox:
 *  Playwright Test adds `--no-sandbox` unless `chromiumSandbox` is true. The
 *  limits, and the unprivileged user namespaces Linux needs (an ubuntu CI is
 *  expected to need the same AppArmor step as `artifact-port.yml`): SKILL.md
 *  § The extractor's own boundary. Dropping this line is a human's explicit
 *  choice: a renderer exploit then runs as the user.
 *  This line REPLACES the project's `use.launchOptions` for this spec, it does
 *  not merge with it (measured on Playwright Test 1.59.1: `args` and `slowMo`
 *  of the config vanish). A project that sets its own `launchOptions` (proxy or
 *  `--host-resolver-rules` args, `executablePath`, `channel`) must spread them
 *  here: `launchOptions: { ...projectLaunchOptions, chromiumSandbox: true }`. */
test.use({ launchOptions: { chromiumSandbox: true } });

/** Serial, for two reasons. Nothing races two workers onto one snapshot file;
 *  and after step 1 fails on a MISMATCH the assertion throws, so step 2 does not
 *  run — which is what makes "a red step 2 is the component or the fixture"
 *  true, rather than possibly a stale reference.
 *
 *  The asymmetry is worth knowing: a MISSING snapshot does not throw. Playwright
 *  writes it and records the failure instead, so step 2 still runs. On a first
 *  run both steps are therefore red — step 1 for writing the reference, step 2
 *  on a real comparison against it — and neither is a defect in the port. */
test.describe.configure({ mode: 'serial' });

/* ---- ADAPT 3: what this project must settle before a screenshot ---------- */

async function settle(page: Page, root: Locator): Promise<void> {
  await expect(root).toBeVisible();
  await page.evaluate(() => document.fonts.ready);
  // Images report complete before they are painted; decode() closes that gap.
  await page.evaluate(() =>
    Promise.all(Array.from(document.images).map((i) => i.decode().catch(() => {}))),
  );
  // Add what else this project needs: a skeleton gone, a chart's animation
  // finished, a web font swapped in. Never a fixed sleep — it is the slowest
  // way to still be flaky.
}

test.describe('fidelity', () => {
  /** Step 1, every run — it is the only thing that keeps the committed
   *  reference tied to the artifact it was made from. Edit the fixture and this
   *  goes red; skip it and a stale reference passes quietly forever. */
  test.describe('reference', () => {
    /** The artifact is arbitrary third-party HTML and the app is authenticated.
     *  `offline` is the control that matters: it stops egress at the transport,
     *  so inline script in the artifact reaches neither the Internet nor
     *  localhost — including this project's own dev server.
     *
     *  Measured on Chromium (rev 1217) under Playwright 1.59.1 on darwin, with
     *  a listener on 127.0.0.1: `offline: true` produced zero hits where the
     *  `offline: false` control produced four — `fetch`, a dynamic image,
     *  `sendBeacon` and a WebSocket upgrade — and `file://` navigation still
     *  succeeded. `page.route` does not cover that set: WebSockets need
     *  `routeWebSocket`, and a service worker bypasses route handlers entirely.
     *  **Firefox and WebKit were not measured**, and `init` generates all three
     *  projects, so confirm `file://` still loads under `offline` there before
     *  trusting a green in a browser this note does not cover. WebRTC was not
     *  tested in any of them.
     *
     *  Its bound, stated rather than implied: `offline` blocks HTTP too, so it
     *  works because the artifact loads over `file://`. A project that serves
     *  the fixture over HTTP must drop `offline` and block egress the long way
     *  — `route` plus `routeWebSocket` plus `serviceWorkers: 'block'` — and
     *  that combination is a surface reduction, not a guarantee.
     *
     *  Empty storage state is the separate, weaker half: no session cookie and
     *  no token in this context. It does not stop requests, and it does not
     *  reach `extraHTTPHeaders` or a project's own authenticated `test`
     *  fixture — check both if this project has them. */
    test.use({ offline: true, storageState: { cookies: [], origins: [] } });

    test('the artifact is the reference', async ({ page }) => {
      await page.goto(artifactUrl());
      const root = page.locator(ARTIFACT_ROOT);
      await settle(page, root);
      await expect(root).toHaveScreenshot(REFERENCE);
    });
  });

  /** Step 2: the check itself. */
  test('the production component matches the artifact under the artifact data', async ({ page }) => {
    // This test may compare against the reference. It must never create it:
    // Playwright's default is `updateSnapshots: 'missing'` — not `'none'` — so
    // whichever test asserts against an absent snapshot writes it, and what
    // this one would write is a screenshot of the app, which § Never forbids
    // committing.
    //
    // Step 1 running first is what normally prevents that. This guard covers
    // the runs where step 1 does not run at all: `--grep`, a line-number run,
    // `--last-failed`, or a `test.only` elsewhere in the project. Measured:
    // reference deleted plus `--grep` on this test, and the guard fires.
    //
    // `snapshotPath` resolves through the same code path as the matcher, so it
    // returns the fully suffixed name and there is no path arithmetic here.
    // It needs Playwright >= 1.53 — see the header.
    const reference = test.info().snapshotPath(REFERENCE, { kind: 'screenshot' });
    expect(
      existsSync(reference),
      `No reference at ${reference}. Step 1 creates it from the artifact — let that test write it, confirm the PNG is the artifact, and commit it. This test must not.`,
    ).toBe(true);

    await page.goto(HARNESS);
    const root = page.locator(COMPONENT_ROOT);
    await settle(page, root);

    // Defaults do the anti-flake work already — animations disabled, caret
    // hidden, a small per-pixel colour tolerance. Start with them and read the
    // pinned version's docs before touching any of it.
    //
    // maxDiffPixelRatio is the one knob, set here with a comment saying what it
    // absorbs, never passed on a run to get past a red. Same for `mask`: it is
    // for content that cannot be deterministic, such as a live clock. Masking a
    // region because it does not match is the fix inverted.
    await expect(root).toHaveScreenshot(REFERENCE);
  });
});
