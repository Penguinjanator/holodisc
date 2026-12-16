import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { BurnSheetModal, writeSpeedOptions } from "../components/BurnSheetModal";
import { expect, test } from "vitest";
import type { BurnProgress } from "../tauriBridge";
import { opticalImageInfo } from "../tauriBridge";
import { burnPhase, estimateBurnSeconds, formatBurnEta, formatBytes, formatDriveRates } from "./burnRates";
import { studioTargetClusters } from "./studioIso";

test("the setup sheet and the disc plan use the same physical capacity and decimal rate", () => {
  const full = studioTargetClusters({ format: "bdr", span: "full" }) * 65_536;
  expect(full).toBe(25_025_314_816);
  expect(formatBytes(full)).toBe("25.03 GB");
  expect(formatBytes(65_536)).toBe("65.5 kB");
  expect(formatBytes(65_536 * 1024)).toBe("67.1 MB");
  expect(estimateBurnSeconds(full, "bdr", "x2", null)).toBeCloseTo(full / 8_990_000, 6);
  expect(estimateBurnSeconds(2_770_000 * 90, "dvdr", "x2", null)).toBe(90);
  expect(estimateBurnSeconds(75 * 2048 * 4 * 60, "cdr700", "x4", null)).toBe(60);
  const props = {
    printQueue: { canAdd: true, add: () => true },
    field: { rMinMm: 24, rMaxMm: 58 }, open: true, isTauri: true, title: "Test", format: "bdr",
    renderStyle: "stereoParallax3D", drives: [{ id: "E:", isVirtual: false }], selectedDriveId: "E:",
    speed: "x2", isoPlan: { totalBytes: full, coveredRadiusMm: [24, 58] },
    probe: null, busyMessage: null, burnProgress: null,
  } as unknown as Parameters<typeof BurnSheetModal>[0];
  const html = renderToStaticMarkup(createElement(BurnSheetModal, props));
  expect(html).toContain("25.03 GB");
  expect(html).toMatch(/class="burn-estimate"[^>]*>~46 min · 2×</);
});

test("Max uses the reported kB/s for matching media and native fallbacks otherwise", () => {
  const disc = { detectedFormat: "bdr", maxWriteSpeedKbs: 8992 } as const;
  expect(estimateBurnSeconds(89_920_000, "bdr", "max", disc)).toBeCloseTo(10, 7);
  expect(estimateBurnSeconds(110_800_000, "dvdr", "max", disc)).toBe(10);
  expect(estimateBurnSeconds(539_400_000, "bdr", "max", null)).toBe(10);
  expect(estimateBurnSeconds(18_432_000, "cdr700", "max", null)).toBe(10);
  expect(estimateBurnSeconds(7_680_000, "cdr700", "max",
    { detectedFormat: "cdr700", maxWriteSpeedKbs: 882 })).toBe(10);
});

test("quick and half disc estimates use the same span sizes as the Mac and native encoders", () => {
  for (const [format, quick, half] of [["bdr", 56_000, 190_928], ["dvdr", 9_000, 34_000]] as const) {
    expect(studioTargetClusters({ format, span: "quickRing" })).toBe(quick);
    expect(studioTargetClusters({ format, span: "halfDisc" })).toBe(half);
  }
});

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

test("preparing the last byte is separate from writing the first cluster", () => {
  const staging: BurnProgress = { ...progress, stage: "probing", clustersWritten: 0, bytesWritten: 0,
    speedMbS: 0, preparationPercent: 75, requestedKbs: null, message: "Preparing disc image 75%. No data written yet." };
  for (const preparationPercent of [0, 75, 100]) {
    expect(burnPhase({ ...staging, preparationPercent })).toEqual({ preparing: true, percent: preparationPercent });
  }
  expect(burnPhase({ ...staging, stage: "writing" })).toEqual({ preparing: false, percent: 0 });
  expect(burnPhase({ ...progress, clustersWritten: 3263 })).toEqual({ preparing: false, percent: 99 });
  expect(burnPhase({ ...progress, stage: "completed" })).toEqual({ preparing: false, percent: 100 });
  const props = {
    printQueue: { canAdd: true, add: () => true },
    field: { rMinMm: 24, rMaxMm: 58 }, open: true, isTauri: true, title: "Test", format: "bdr", renderStyle: "stereoParallax3D",
    drives: [{ id: "E:", isVirtual: false }], selectedDriveId: "E:", speed: "x2",
    isoPlan: { totalBytes: progress.totalBytes, coveredRadiusMm: [24, 58] },
    busyMessage: null, burnProgress: staging,
  } as Parameters<typeof BurnSheetModal>[0];
  const html = renderToStaticMarkup(createElement(BurnSheetModal, props));
  expect(html).toContain("Preparing disc image");
  expect(html).toContain("No data written yet.");
  expect(html.match(/>75%<\/span>/g)).toHaveLength(1);
  expect(html).toContain("width:75%");
  expect(html).not.toContain("Burning Hologram Disc");
  expect(html).not.toContain("405 nm");
});

test("does not invent rates or an ETA when measurements are missing", () => {
  expect(formatDriveRates({ ...progress, driveEndKbs: null })).toBe("Requested 17,980 kB/s · Drive rates unavailable");
  expect(formatBurnEta({ ...progress, speedMbS: 0 })).toBeNull();
  expect(formatBurnEta({ ...progress, stage: "probing" })).toBeNull();
  expect(formatBurnEta({ ...progress, stage: "finalizing" })).toBeNull();
});

test("the active burn sheet replaces its fixed-speed estimate with live telemetry", () => {
  const props = {
    printQueue: { canAdd: true, add: () => true },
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
      printQueue: { canAdd: true, add: () => true },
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
  expect(sheet("Archgon", "VERBAT-IMe-000")).toContain("MK-BX6A031 S-0824");
  expect(sheet("Archgon", "VERBAT IMf")).not.toContain("Check the hub");
  expect(sheet("BD-RW BDR-UD03", "CMCMAG/BA5/0")).toContain("no visible image");
  expect(sheet("BP71N", "CMCMAG BA5")).not.toContain("calibration rings");
  expect(sheet("Optical Drive", "VERBAT IMf")).toContain("Match spiral calibration to Verbatim HTL");
  expect(sheet("Virtual", "VERBAT IMe", true)).not.toContain("No verified preset");
});

test("the drive test records only a completed test with the captured identity, even after ejection", () => {
  const render = (stage: BurnProgress["stage"], key: string | null, tag = "cmcmagBA5") => {
    const props = {
      printQueue: { canAdd: true, add: () => true },
      field: { rMinMm: 24, rMaxMm: 58 }, open: true, isTauri: true, title: "Test", format: "bdr", renderStyle: "stereoParallax3D",
      drives: [], selectedDriveId: "", probe: null, speed: "x2", busyMessage: null,
      burnProgress: { ...progress, stage }, driveTest: { tag, key, mediaPreset: "cmcmagBA5" },
      viewingInstruction: "Project white light",
    } as unknown as Parameters<typeof BurnSheetModal>[0];
    return renderToStaticMarkup(createElement(BurnSheetModal, props));
  };
  expect(render("completed", "captured")).toContain("straightest group");
  expect(render("completed", "captured")).toContain('type="file"');
  expect(render("completed", null)).not.toContain("straightest group");
  expect(render("completed", "captured")).not.toContain('value="verify"');
  const verification = render("completed", "captured", "cmcmagBA5#-56");
  expect(verification).toContain("6 · -56°");
  expect(verification).not.toContain('type="file"');
  expect(verification).not.toContain("Save profile");
  for (const stage of ["failed", "cancelled", "writing"] as const)
    expect(render(stage, "captured", "cmcmagBA5#-56")).not.toContain('value="verify"');
  for (const invalid of ["cmcmagBA5#61", "cmcmagBA5#-56.2", "cmcmagBA5#-56#", "cmcmagBA5#", "dvdR47#-56"])
    expect(() => opticalImageInfo(invalid as Parameters<typeof opticalImageInfo>[0])).toThrow();
  expect(opticalImageInfo("cmcmagBA5#-56")).toMatchObject({
    verificationTrim: -56, mediaPreset: "cmcmagBA5", clusters: 131072, parallax: false,
  });
  for (const stage of ["failed", "cancelled", "writing"] as const)
    expect(render(stage, "captured")).not.toContain("straightest group");
  for (const id of ["HD_FP_EXPERIMENT", "HD_FP_CAL"]) {
    const html = render("completed", "captured", id);
    expect(html).toContain("Full parallax");
    expect(html).not.toContain("straightest group");
    expect(html).not.toContain('type="file"');
  }
  if (import.meta.env.MODE === "nightly") {
    const reference = render("completed", null, "HD_REF_LINES");
    expect(reference).toContain("Reference Lines.html");
    expect(reference).not.toContain("straightest group");
    expect(opticalImageInfo("HD_REF_LINES")).toMatchObject({ reference: true, parallax: false, clusters: 381856 });
    const radial = render("completed", null, "HD_FP_RADIAL");
    expect(radial).toContain("Center a 532 nm point light 530 mm above the disc.");
    expect(radial).not.toContain("Project white light");
    expect(radial).not.toContain("straightest group");
    expect(opticalImageInfo("HD_FP_RADIAL")).toMatchObject({
      clusters: 381856, mediaPreset: "cmcmagBA5", parallax: true,
    });
    expect(render("completed", null, "HD_FP_EXPERIMENT")).toContain("60 mm to the right of center");
    expect(render("completed", null, "HD_FP_CAL")).not.toContain("532 nm");
  } else {
    expect(() => opticalImageInfo("HD_REF_LINES")).toThrow(/Unsupported/);
    expect(() => opticalImageInfo("HD_FP_RADIAL")).toThrow(/Unsupported/);
    expect(render("completed", null, "HD_FP_EXPERIMENT")).toContain("Project white light");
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
