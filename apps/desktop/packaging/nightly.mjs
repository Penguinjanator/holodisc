import { spawnSync } from "node:child_process";
import { copyFileSync } from "node:fs";
import { join, resolve } from "node:path";

// A later stable packaging command must never pick up the Nightly executable.
const target = resolve("src-tauri/target/nightly");
const result = spawnSync(process.execPath, [
  "node_modules/@tauri-apps/cli/tauri.js", "build", "--no-bundle",
  "--config", "src-tauri/tauri.nightly.conf.json",
], { env: { ...process.env, CARGO_TARGET_DIR: target }, stdio: "inherit" });
if (result.error) throw result.error;
if (result.status !== 0) process.exit(result.status ?? 1);
const ext = process.platform === "win32" ? ".exe" : "";
copyFileSync(join(target, "release", "holodisc-desktop" + ext), join(target, "HoloDisc Nightly" + ext));
