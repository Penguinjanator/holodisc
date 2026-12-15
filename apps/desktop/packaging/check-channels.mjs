// Check the emitted code, including lazy chunks and Vite worker assets.
import { strict as assert } from "node:assert";
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";

for (const [dir, nightly] of [["dist", false], ["src-tauri/target/nightly-web", true]]) {
  const assets = join(dir, "assets");
  const scripts = readdirSync(assets).filter(name => name.endsWith(".js"));
  assert.ok(scripts.length, dir);
  const code = scripts.map(name => readFileSync(join(assets, name), "utf8")).join("\n");
  for (const marker of ["Nightly — Experimental build", "org.holodisc.nightly.visible", "HD_REF_LINES", "HD_FP_RADIAL", "Center a 532 nm point light"]) {
    assert.equal(code.includes(marker), nightly, `${dir} / ${marker}`);
  }
  for (const marker of ["Full parallax preview", "Drive calibration", "HD_FP_EXPERIMENT", "HD_FP_CAL"]) {
    assert.ok(code.includes(marker), dir + " / " + marker);
  }
  assert.ok(scripts.some(name => name.startsWith("pupil.worker-")), dir);
}
