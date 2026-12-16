import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, test } from "vitest";
import type { DiscFormat } from "@holodisc/optical/dvd";
import type { DiscProbe } from "../tauriBridge";
import { BurnDetails } from "../components/BurnHistory";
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
  expect(html).toMatch(/btn-pill-cta[^>]*>.*?Simulate<\/span>/);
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
    expect(html).toContain("<h2>Drive Calibration</h2>");
    expect(html).toContain("Write Speed");
    expect(html).toContain("Optical Drive");
    expect(html).not.toContain("Use 3D Stereo");
    expect(html).not.toContain("Add to Queue");
    expect(html).not.toContain("<span>Coverage</span>");
    expect(html).not.toContain("btn-pill-cta");
    expect(html).toContain(">Done</button>");
    expect(html).toContain("Start with a blank disc");
    expect(html).toContain("I already burned a disc");
    expect(html).not.toContain("Hide test");
    expect(html).not.toContain("Prepare five-ring test…");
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

test.each(["windows", "linux"])("%s blocks LTH even if a stale probe claims readiness", os => {
  const html = sheet({ ...ready, bdPolarity: "lth" }, undefined, os);
  expect(html).toContain("LTH BD-R is not supported");
  expect(html).toContain("Drive compatibility");
  expect(html).toMatch(disabled);
  expect(html).not.toContain("Ready · Blank");
  expect(sheet(ready, undefined, os)).toContain("Check the label for HTL");
  expect(sheet({ ...ready, bdPolarity: "htl" }, undefined, os)).not.toContain("Check the label for HTL");
});

test("only physical failures offer a burn report and DVD close guidance", () => {
  const failure = { stage: "failed", failedAt: "closingTrack", message: "CLOSE TRACK failed: SCSI sense 5/72/03",
    bytesWritten: 65536, totalClusters: 1, clustersWritten: 1, radiusMm: 24, elapsedSecs: 1, speedMbS: 0,
    totalBytes: 65536, usedWrite10Fallback: false } as const;
  const html = sheet(null, undefined, "linux", physical, "dvdr", { burnProgress: failure });
  expect(html).toContain("Copy burn details");
  expect(html).toContain("Review burn report");
  expect(html).not.toContain("What do you see?");
  expect(html).not.toContain("github.com/blosmo/holodisc/issues/new");
  expect(html).toContain("finish the DVD");
  const dryRun = sheet(null, undefined, "linux", virtual("dvdr"), "dvdr", { burnProgress: failure });
  expect(dryRun).not.toContain("Copy burn details");
  expect(dryRun).not.toContain("Review burn report");
  expect(dryRun).not.toContain("finish the DVD");
});

test.each(["windows", "linux"])("%s keeps burn essentials visible and defers optional detail", os => {
  const hardware = { ...ready, bdPolarity: "htl", mediaId: "CMCMAG BA5" } as const;
  const parallax = { active: 8, travel: 4, changed: 1, warning: false };
  const html = sheet(hardware, undefined, os, physical, "bdr", { parallax, onOpenReview: () => {} });
  for (const label of ["Optical Drive", "Drive calibration", "Run Review…", "<span>Coverage</span>", "Write Speed", "Add to Queue"])
    expect(html).toContain(label);
  expect(html).toContain('aria-expanded="false"');
  expect(html).not.toContain("Radial Disc Map");
  expect(html).not.toContain("Export .iso");
  expect(html).not.toContain("estimated movement");
  expect(html).not.toContain("Ready · Blank BD-R SRM in USB writer");
  const dim = sheet(hardware, undefined, os, physical, "bdr", { parallax: { ...parallax, active: 4, warning: true } });
  expect(dim).toContain("Some views are dim.");
});

test.each(["windows", "linux"])("%s distinguishes cancellable test preparation from writing", os => {
  const html = sheet(ready, undefined, os, physical, "bdr", {
    calibrationOrigin: "drive", testPreparation: 0.38, busyMessage: "Preparing five-ring test…",
  });
  expect(html).toContain("<h2>Drive Calibration</h2>");
  expect(html).toContain("<strong>Preparing five-ring test</strong>");
  expect(html).toContain('value="0.38"');
  expect(html).toContain("38% · Nothing has been written");
  expect(html).toContain(">Cancel</button>");
  expect(html).not.toContain("Cancel Burn");
  expect(html).not.toContain("Run in Background");
  expect(html).not.toContain("Choose ISO");
});

test.each(["windows", "linux"])("%s first setup opens the guide without arming a write", os => {
  const html = sheet(null, undefined, os, virtual("bdr"), "bdr", { calibrationOrigin: "setup" });
  expect(html).toContain("Start with a blank disc");
  expect(html).toContain("I already burned a disc");
  expect(html).not.toContain("Prepare five-ring test…");
  expect(html).not.toContain("btn-pill-cta");
});

test.each(["windows", "linux"])("%s shows one explicit burn action only after preparation", os => {
  const options = { calibrationOrigin: "drive" as const, testPreparation: 1, busyMessage: "Preparing five-ring test…" };
  const working = sheet(ready, undefined, os, physical, "bdr", options);
  expect(working).toContain('aria-label="Five-ring BD-R test"');
  expect(working).not.toContain(">Burn test disc</button>");
  const review = sheet(ready, undefined, os, physical, "bdr", {
    ...options, testReview: { details: "Writer · CMCMAG BA5 · 2×", approve: () => { throw Error("automatic write"); } },
  });
  expect(review).toContain("<h2>Drive Calibration</h2>");
  expect(review).toContain("Writer · CMCMAG BA5 · 2×");
  expect(review.match(/>Burn test disc<\/button>/g)).toHaveLength(1);
  expect(review).toContain(">Cancel</button>");
  expect(review).not.toContain("<progress");
});

test.each(["windows", "linux"])("%s asks for visual evidence after a completed calibration write", os => {
  const burnProgress = { stage: "completed", message: "Done", bytesWritten: 65536, totalClusters: 1,
    clustersWritten: 1, radiusMm: 24, elapsedSecs: 1, speedMbS: 0, totalBytes: 65536, usedWrite10Fallback: false } as const;
  const html = sheet(null, undefined, os, physical, "bdr", {
    burnProgress, driveTest: { key: "test", mediaPreset: "cmcmagBA5" },
  });
  expect(html).toContain('aria-current="step">Inspect');
  expect(html).toContain("<h2>Drive Calibration</h2>");
  expect(html).toContain("I see the bars");
  expect(html).toContain("I only see circles");
  expect(html).toMatch(/class="cal-comparison"[^>]*hidden[^>]*inert/);
  expect(html).not.toContain("Save profile");
  expect(html).not.toContain("laser-chamber");
  const regular = sheet(null, undefined, os, physical, "bdr", { burnProgress });
  expect(regular).not.toContain("I see the bars");
  expect(regular).toContain("Rings only");
  expect(regular).toContain("Review burn report");
  expect(regular).not.toContain("github.com/blosmo/holodisc/issues/new");
});

test("the private draft has illustrated choices and keeps filtered diagnostics collapsed", () => {
  const report = "Drive: LG WH14NS40 · Firmware: 1.03\nProject: /home/alex/main.iso";
  const html = renderToStaticMarkup(createElement(BurnDetails, { report }));
  expect(html.match(/aria-pressed="false"/g)).toHaveLength(5);
  expect(html.match(/class="burn-result-disc"/g)).toHaveLength(5);
  expect(html).not.toContain("<select");
  expect(html).toContain('aria-expanded="false"');
  expect(html).toMatch(/<pre[^>]*hidden[^>]*>Drive: LG WH14NS40/);
  expect(html).not.toContain("/home/alex");
  expect(html).toContain("Open report");
  expect(html).toContain("Copy burn details");
  const empty = renderToStaticMarkup(createElement(BurnDetails, { report: "" }));
  expect(empty).toContain("Open report");
  expect(empty).not.toMatch(/checkbox|aria-pressed|Copy burn details/);
});
