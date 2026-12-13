import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { BurnSheetModal, writeSpeedOptions } from "../components/BurnSheetModal";
import { expect, test } from "vitest";
import type { BurnProgress } from "../tauriBridge";
import { formatBurnEta, formatDriveRates } from "./burnRates";

const progress: BurnProgress = {
  stage: "writing", bytesWritten: 64 * 65536, totalBytes: 3264 * 65536,
  clustersWritten: 64, totalClusters: 3264, radiusMm: 24.1, elapsedSecs: 2,
  speedMbS: 2, requestedKbs: 17980, driveStartKbs: 8992, driveEndKbs: 17980,
  usedWrite10Fallback: false, message: "",
};

test("distinguishes requested speed, the drive profile and actual throughput", () => {
  expect(formatDriveRates(progress)).toBe("Requested 17,980 kB/s · Drive start 8,992 kB/s · End 17,980 kB/s");
  expect(formatBurnEta(progress)).toBe("~1m 40s left");
  expect(formatBurnEta({ ...progress, requestedKbs: 8992, driveEndKbs: 26970 })).toBe("~1m 40s left");
  expect(formatBurnEta({ ...progress, speedMbS: 4 })).toBe("~50s left");
});

test("does not invent rates or an ETA when measurements are missing", () => {
  expect(formatDriveRates({ ...progress, driveEndKbs: null })).toBe("Requested 17,980 kB/s · Drive rates unavailable");
  expect(formatBurnEta({ ...progress, speedMbS: 0 })).toBeNull();
  expect(formatBurnEta({ ...progress, stage: "probing" })).toBeNull();
  expect(formatBurnEta({ ...progress, stage: "finalizing" })).toBeNull();
});

test("the active burn sheet replaces its fixed-speed estimate with live telemetry", () => {
  const props = {
    field: { rMinMm: 24, rMaxMm: 58 }, open: true, isTauri: true, title: "Test", format: "bdr", renderStyle: "stereoParallax3D",
    drives: [{ id: "E:", isVirtual: false }], selectedDriveId: "E:", speed: "x4",
    isoPlan: { totalBytes: progress.totalBytes, coveredRadiusMm: [24, 58] },
    busyMessage: null, burnProgress: progress,
  } as Parameters<typeof BurnSheetModal>[0];
  const html = renderToStaticMarkup(createElement(BurnSheetModal, props));
  expect(html).toContain("Requested 17,980 kB/s · Drive start 8,992 kB/s · End 17,980 kB/s");
  expect(html).toContain("Measured 2.0 MiB/s");
  expect(html).toContain("~1m 40s left");
  expect(html).not.toContain("at 4×");
});

test("warns before burning the reported combinations without blacklisting other drives", () => {
  function sheet(product: string, mediaId: string, isVirtual = false) {
    const props = {
      field: { rMinMm: 24, rMaxMm: 58 }, open: true, isTauri: true, title: "Test", format: "bdr", renderStyle: "stereoParallax3D",
      drives: [{ id: "E:", isVirtual }], selectedDriveId: "E:", speed: "x2",
      isoPlan: { totalBytes: progress.totalBytes, coveredRadiusMm: [24, 58] },
      busyMessage: null, burnProgress: null, probe: { ready: true, product, mediaId },
      mediaPreset: "cmcmagBA5", onMediaPresetChange: () => {},
    } as unknown as Parameters<typeof BurnSheetModal>[0];
    return renderToStaticMarkup(createElement(BurnSheetModal, props));
  }
  const buffalo = sheet("Optical Drive", "VERBAT IMe");
  expect(buffalo).toContain("No verified preset");
  expect(buffalo).not.toContain("Auto-Match");
  expect(sheet("BD-RW BDR-UD03", "CMCMAG/BA5/0")).toContain("no visible image");
  expect(sheet("BP71N", "CMCMAG BA5")).not.toContain("calibration rings");
  expect(sheet("Optical Drive", "VERBAT IMf")).toContain("Match spiral calibration to Verbatim HTL");
  expect(sheet("Virtual", "VERBAT IMe", true)).not.toContain("No verified preset");
});

test("the drive test records only a completed test with the captured identity, even after ejection", () => {
  const render = (stage: BurnProgress["stage"], key: string | null, tag = "cmcmagBA5") => {
    const props = {
      field: { rMinMm: 24, rMaxMm: 58 }, open: true, isTauri: true, title: "Test", format: "bdr", renderStyle: "stereoParallax3D",
      drives: [], selectedDriveId: "", probe: null, speed: "x2", busyMessage: null,
      burnProgress: { ...progress, stage }, driveTest: { tag, key, mediaPreset: "cmcmagBA5" },
    } as unknown as Parameters<typeof BurnSheetModal>[0];
    return renderToStaticMarkup(createElement(BurnSheetModal, props));
  };
  expect(render("completed", "captured")).toContain("straightest group");
  expect(render("completed", "captured")).toContain('type="file"');
  expect(render("completed", null)).not.toContain("straightest group");
  for (const stage of ["failed", "cancelled", "writing"] as const)
    expect(render(stage, "captured")).not.toContain("straightest group");
  for (const id of ["HD_FP_EXPERIMENT", "HD_FP_CAL"]) {
    const html = render("completed", "captured", id);
    expect(html).toContain("Full parallax");
    expect(html).not.toContain("straightest group");
    expect(html).not.toContain('type="file"');
  }
});

test("only advertised fast BD-R strategies appear, including at the drive limit", () => {
  expect(writeSpeedOptions(2, "x2", ["x2"])).toEqual(["x2"]);
  expect(writeSpeedOptions(4, "x2", ["x2", "x4"])).toEqual(["x2", "x4"]);
  expect(writeSpeedOptions(6, "x4", ["x2", "x6"])).toEqual(["x2", "x6"]);
  expect(writeSpeedOptions(6, "x2", ["x4", "x6"])).toEqual(["x4", "x6"]);
  expect(writeSpeedOptions(6, "x4", [])).toEqual(["x2", "max"]);
  expect(writeSpeedOptions(undefined, "x4", [])).toEqual(["x2", "max"]);
});
