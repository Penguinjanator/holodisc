import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, test } from "vitest";
import type { DiscFormat } from "@holodisc/optical/dvd";
import type { DiscProbe } from "../tauriBridge";
import { BurnSheetModal } from "../components/BurnSheetModal";
import { driveAfterScan, driveReadiness } from "./driveReadiness";

const physical = { id: "E:", isVirtual: false, displayName: "USB writer" };
const ready = { ready: true, isBlank: true, detectedFormat: "bdr", profile: 0x41,
  profileName: "BD-R SRM", warning: null, product: "Writer" } as const;
const formats: DiscFormat[] = ["bdr", "dvdr", "cdr700"];
const virtual = (format: DiscFormat) => ({ id: `virtual://${format}`, isVirtual: true, displayName: "Dry run" });

describe("Drive readiness", () => {
  test("losing the selected writer never silently selects another one after repeated scans", () => {
    const first = { ...physical, product: "Writer A" };
    const second = { ...physical, id: "F:", product: "Writer B" };
    const fallback = { ...virtual("bdr"), product: "Virtual" };
    const initial = driveAfterScan(null, [first, second, fallback]);
    expect(initial).toBe("E:");
    const disconnected = driveAfterScan(initial, [second, fallback]);
    expect(disconnected).toBe(fallback.id);
    expect(driveAfterScan(disconnected, [second, fallback])).toBe(fallback.id);
    expect(driveAfterScan(disconnected, [second, first, fallback])).toBe(fallback.id);
    expect(driveAfterScan("F:", [first, second, fallback])).toBe("F:");
    expect(driveAfterScan("E:", [second])).toBe("");
  });

  test.each(formats)("requires the correct blank disc for %s", (format) => {
    for (const detectedFormat of formats) {
      const probe = { ...ready, detectedFormat };
      expect(driveReadiness(physical, probe, format).canStart).toBe(detectedFormat === format);
      expect(driveReadiness(virtual(detectedFormat), null, format).canStart).toBe(detectedFormat === format);
      expect(driveReadiness(physical, { ...probe, isBlank: false }, format).canStart).toBe(false);
    }
  });

  test("a missing drive, pending scan, unreadable disc or failed refresh blocks even a stale ready result", () => {
    expect(driveReadiness(undefined, ready, "bdr").canStart).toBe(false);
    expect(driveReadiness(physical, null, "bdr").canStart).toBe(false);
    expect(driveReadiness(physical, { ...ready, detectedFormat: null }, "bdr").canStart).toBe(false);
    expect(driveReadiness(physical, { ...ready, ready: false }, "bdr").canStart).toBe(false);
    expect(driveReadiness(physical, ready, "bdr", "Drive offline")).toMatchObject({
      canStart: false, message: "Drive offline",
    });
  });
});

function sheet(probe: Partial<DiscProbe> | null, error?: string, os = "linux", drive = physical, format: DiscFormat = "bdr",
  options: Partial<Parameters<typeof BurnSheetModal>[0]> = {}) {
  const props = {
    printQueue: { canAdd: true, add: () => true },
    open: true, title: "Test", format, renderStyle: "stereoParallax3D", span: "full",
    field: { rMinMm: 24, rMaxMm: 58 }, isoPlan: { totalBytes: 65536, coveredRadiusMm: [24, 58] },
    isTauri: true, hostPlatform: { os }, drives: [drive], selectedDriveId: drive.id,
    probe, probeError: error, speed: "x2", busyMessage: null, burnProgress: null, onDriveTest: () => {}, ...options,
  } as unknown as Parameters<typeof BurnSheetModal>[0];
  return renderToStaticMarkup(createElement(BurnSheetModal, props));
}

const disabled = /<button[^>]*btn-pill-cta[^>]*disabled/;

test.each(["windows", "linux"])("%s shows the true reason and blocks a physical write", (os) => {
  const pending = sheet(null, undefined, os);
  expect(pending).toContain("Checking the drive");
  expect(pending).toMatch(/<button[^>]*class="btn"[^>]*>Add to Queue<\/button>/);
  expect(pending).not.toMatch(/<button[^>]*disabled[^>]*>Add to Queue/);
  expect(pending).toMatch(disabled);
  const denied = sheet(null, "Permission denied opening /dev/sr2", os);
  expect(denied).toContain("Permission denied opening /dev/sr2");
  expect(denied).toMatch(disabled);
  expect(denied).not.toContain("Insert a blank");
  expect(denied.includes("Linux drive setup")).toBe(os === "linux");
  const mounted = sheet({ ...ready, ready: false, warning: "This drive is mounted." }, undefined, os);
  expect(mounted).toContain("This drive is mounted.");
  expect(mounted).toMatch(disabled);
  const dvd = sheet({ ...ready, detectedFormat: "dvdr", profileName: "DVD+R" }, undefined, os);
  expect(dvd).toContain("The drive contains DVD+R");
  expect(dvd).not.toContain("Ready · Blank");
  expect(dvd).toMatch(disabled);
  const ok = sheet(ready, undefined, os);
  expect(ok).toContain("Ready · Blank BD-R SRM");
  expect(ok).toContain("btn-pill-cta");
  expect(ok).not.toMatch(disabled);
});

test("Linux offers an actual setup link and a working virtual option without a physical probe", () => {
  const html = sheet(null, undefined, "linux", virtual("bdr"));
  expect(html).toContain("Linux drive setup");
  expect(html).toContain("AppImage");
  expect(html).not.toContain("packaging/linux/install-udev-rules.sh");
  expect(html).toContain("Run Virtual Dry-Run");
  expect(html).not.toMatch(disabled);
});

test.each(["windows", "linux"])("%s makes photo analysis available before loading a blank BD-R", os => {
  for (const drive of [physical, virtual("bdr")]) {
    const burn = sheet(null, undefined, os, drive);
    expect(burn).toContain('aria-label="Drive calibration"');
    expect(burn).not.toContain("Import photo…");
    expect(burn).not.toContain("New test");
    if (drive.isVirtual) expect(burn).toContain("No disc will be written.");
    const html = sheet(null, undefined, os, drive, "bdr", {
      calibrationOrigin: "drive", renderStyle: "crispHologram", has3DModel: true,
    });
    expect(html).toContain("<h2>Drive calibration</h2>");
    expect(html).toContain("Write Speed");
    expect(html).toContain("Optical Drive");
    expect(html).not.toContain("Use 3D Stereo");
    expect(html).not.toContain("Add to Queue");
    expect(html).not.toContain("Burn Coverage");
    expect(html).not.toContain("Run Virtual Dry-Run");
    expect(html).toContain(">Done</button>");
    expect(html).toContain("Import photo…");
    expect(html).toContain("New test");
    expect(html).not.toContain("Choose test or parallax ISO");
    expect(html).not.toContain("drive-test --stock");
    expect(html).not.toContain("for this burn");
  }
  const shortcut = sheet(null, undefined, os, physical, "bdr", { calibrationOrigin: "fromBurn" });
  expect(shortcut).toContain("Back to Burn Disc");
  expect(shortcut).toContain("Checking the drive");
  for (const format of ["dvdr", "cdr700"] as const) {
    expect(sheet(null, undefined, os, physical, format)).not.toContain("Drive calibration");
  }
});
