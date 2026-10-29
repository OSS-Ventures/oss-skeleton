// Test driver for bundle.mjs: prints what a caller would see, or `ERR <message>` and exit 2.
import fs from "node:fs";
import { BundleError, assertOutputsClear, readBundle, resolveBundle } from "../bundle.mjs";

const [cmd, target, extra] = process.argv.slice(2);
const view = (b) => ({
  origin: b.origin,
  entryKey: b.entryKey,
  sha256: b.sha256,
  same: b.sha256 === b.bundle.sha256,
  keys: [...b.files.keys()].sort(),
  types: Object.fromEntries([...b.files].map(([k, f]) => [k, f.type])),
  bodies: Object.fromEntries([...b.files].map(([k, f]) => [k, f.body.toString("utf8")])),
  listed: b.bundle.files.map((f) => f.path),
  entry: b.bundle.entry,
  bundle: b.bundle,
});
try {
  if (cmd === "read") console.log(JSON.stringify(view(resolveBundle(target))));
  else if (cmd === "snapshot") {
    // Swap `extra` for a symlink to /etc/hosts after the intake returned.
    const b = readBundle(target);
    const before = JSON.stringify(view(b));
    fs.rmSync(extra);
    fs.symlinkSync("/etc/hosts", extra);
    console.log(before === JSON.stringify(view(b)) ? "UNCHANGED" : "CHANGED");
  } else if (cmd === "hardlink") {
    // Make `extra` (a path in argv[5]) a hard link of argv[4] (or a fresh file) after the intake.
    const [, , , , source, linkPath] = process.argv;
    const b = readBundle(target);
    if (source) fs.linkSync(source, linkPath); else fs.writeFileSync(linkPath, "y");
    try { assertOutputsClear(b, target, [linkPath]); console.log("ALLOWED"); } catch (e) {
      if (!(e instanceof BundleError)) throw e;
      console.log("REFUSED");
    }
    fs.rmSync(linkPath);
  } else throw new Error(`unknown command ${cmd}`);
} catch (e) {
  if (!(e instanceof BundleError)) throw e;
  console.log(`ERR ${e.message}`);
  process.exitCode = 2;
}
