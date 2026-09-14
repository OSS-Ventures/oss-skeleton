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
 * First run: the reference does not exist yet, so the first test writes it and
 * fails saying so, and serial mode skips the second. Open the PNG, confirm it
 * is the artifact, run again. From then on a failure in the first test means
 * the artifact file moved, not that the component is wrong.
 *
 * JavaScript project: rename to `.spec.js` and drop the type annotation on
 * `settle`. Nothing else here is TypeScript.
 */
import { expect, test, type Page, type Locator } from '@playwright/test';

/* ---- ADAPT 1: the two renders ------------------------------------------- */

/** The pinned copy from phase 0, served or loaded as a file. Never the live
 *  artifact URL — a reference that can change between runs is not one. */
const ARTIFACT = 'file:///absolute/path/to/fixtures/artifact.html';

/** Route, story or harness page that renders the production component with the
 *  artifact fixture as props. The project provides this; the skill does not. */
const HARNESS = 'http://localhost:3000/__fidelity/product-card';

/** One root per side, not a tree of anchors: the block being ported in the
 *  artifact, and that component's root in the app. */
const ARTIFACT_ROOT = '#product-card';
const COMPONENT_ROOT = '[data-testid="product-card"]';

/** Both tests pass this same name on purpose — the default snapshot path keys
 *  on the argument, not on the test title, so the two address one file. Confirm
 *  that against the Playwright version this project pins before relying on it. */
const REFERENCE = 'product-card.png';

/* ---- ADAPT 2: the measurement conditions -------------------------------- */

/** The width the artifact was designed at (phase 0). Add a second describe
 *  block per breakpoint that matters, each with its own REFERENCE name. */
test.use({ viewport: { width: 1280, height: 900 } });

/** Serial, so the first run cannot race two workers onto one snapshot file and
 *  so a stale reference skips the comparison instead of reporting a mismatch
 *  the component did not cause. */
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
  /** No storage state: the artifact is arbitrary third-party HTML and the app
   *  is authenticated, so this context holds no session cookie and no token
   *  while it renders. Do not remove this to "keep both tests identical". */
  test.describe('reference', () => {
    test.use({ storageState: { cookies: [], origins: [] } });

    test('the artifact is the reference', async ({ page }) => {
      await page.goto(ARTIFACT);
      const root = page.locator(ARTIFACT_ROOT);
      await settle(page, root);
      await expect(root).toHaveScreenshot(REFERENCE);
    });
  });

  test('the production component matches it under the artifact data', async ({ page }) => {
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
