import { normalizeMesh } from "@holodisc/optical/multiview";
import { targetView } from "@holodisc/optical/fullParallax";
import { placeModelLayersMm } from "./stereoProjector";

import { readFileSync, existsSync } from "node:fs";
import { resolve, join } from "node:path";
import { expect, test } from "vitest";
import { decodeHdm1Mesh } from "./starterMeshes";
import { composeStudioField, composeStudioPreviewField, createDocumentFromTemplate, createShapeLayer, stereoEyePreviewTiltDeg } from "./studioEngine";
import { buildOpticalLutPayload, fullBandEyeResponse } from "./opticalParity";
import { applyDesignAgentOperations } from "./discDesignAgent";
import { fitParallax, focusFrontFace } from "./parallax";

const root = existsSync("../core/schema") ? ".." : "../..";
const fixture = resolve(root, "core/schema/fixtures/Windows.holodisc");
const project = JSON.parse(readFileSync(join(fixture, "project.json"), "utf8"));
const layer = project.layers[0];
const customMesh = decodeHdm1Mesh(readFileSync(join(fixture, layer.mesh)), layer.name);
const logo = createShapeLayer("star", { ...layer, customMesh });
const doc = { ...createDocumentFromTemplate("blank"), layers: [logo] };
function measure(model: typeof logo) {
  const d = { ...doc, layers: [model] };
  const field = composeStudioField(d, { radialBins: 96, angularBins: 512 });
  return buildOpticalLutPayload(d, field, undefined, {
    audit: true,
    radialBins: 96,
    angularBins: 512,
    rasterSize: 384,
  }).parallax!;
}
test("the solid logo moves across all eight projected views", () => {
  const report = measure(logo);
  expect(report.active).toBe(8);
  expect(report.travel).toBeGreaterThan(6);
  expect(report.warning).toBe(false);
  expect(measure({ ...logo, spectralTint: "prismSpectrum" }).active).toBeLessThan(8);
  expect(measure({ ...logo, depthScale: 0.1 }).warning).toBe(true);
});
test("depth fitting preserves original values and skips other media", () => {
  const shallow = { ...logo, depthScale: 0.2 };
  expect(fitParallax(doc, shallow).depthScale).toBeCloseTo(77.6 / 78, 3);
  expect(shallow.depthScale).toBe(0.2);
  expect(fitParallax({ ...doc, format: "dvdr" }, shallow)).toBe(shallow);
});

test("the portable logo reveals different sides along each pupil axis", () => {
  const placed = placeModelLayersMm(doc, () => customMesh);
  const corners = [
    [-8, 0],
    [8, 0],
    [0, -8],
    [0, 8],
  ].map(([h, v]) => targetView(placed, h, v, 1, 39, 39)[0]);
  expect(corners.map(Boolean)).toEqual([true, false, true, false]);
});

test("focusing a face removes its view-to-view shift without flattening the logo or changing other settings", () => {
  const bounds = (l: typeof logo) => {
    const [model] = placeModelLayersMm({ ...doc, layers: [l] }, () => l.customMesh!);
    const z = model.triPositions.filter((_, i) => i % 3 === 2);
    return [Math.min(...z), Math.max(...z)];
  };
  for (const fillMode of ["cover", "ring"] as const) {
    const original = { ...logo, customMesh: normalizeMesh(customMesh), fillMode, zOffsetMm: 1.85, stereoViewMask: 0x7e, spectralTint: "prismSolar" as const };
    const focused = focusFrontFace(doc, original);
    const [lo, hi] = bounds(original);
    const [back, front] = bounds(focused);
    expect(front).toBeCloseTo(0, 5);
    expect(hi - lo).toBeCloseTo(front - back, 5);
    expect(hi).toBeGreaterThan(1.85);
    expect({ ...focused, zOffsetMm: original.zOffsetMm }).toEqual(original);
    expect(focusFrontFace(doc, focused)).toBe(focused);
  }
  // An unnormalized oversize import still respects the inspector travel limit.
  expect(focusFrontFace(doc, { ...logo, fillMode: "ring" }).zOffsetMm).toBe(-15);
  expect(focusFrontFace({ ...doc, format: "dvdr" }, logo)).toBe(logo);
  expect(focusFrontFace({ ...doc, stereoViewPreset: "ultraBrightPair" }, logo)).toBe(logo);
});


test("the agent’s 532 nm preset never falls back to the full-band eight-view carriers", async () => {
  const { nextDoc: d } = await applyDesignAgentOperations(doc, [{ op: "setProject", stereoViewPreset: "narrowband8" }]);
  expect(d.stereoViewPreset).toBe("narrowband532");
  const options = { radialBins: 16, angularBins: 64, rasterSize: 96 };
  const payload = buildOpticalLutPayload(d, composeStudioField(d, options), undefined, options);
  expect(payload.animCarrierCount).toBe(32);
  expect(payload.animPatternWeights.some(value => value > 0)).toBe(true);
  expect(payload.animPatternWeights.every(value => Number.isFinite(value) && value >= 0)).toBe(true);
});

const previewBins = { radialBins: 40, angularBins: 160 };

test.each(["left", "right"] as const)("%s eye weights masked views of the Windows logo", eye => {
  const tilt = stereoEyePreviewTiltDeg(eye, doc.stereoViewPreset);
  const energy = (mask: number) => composeStudioPreviewField(
    { ...doc, layers: [{ ...logo, stereoViewMask: mask }] }, tilt, previewBins,
  ).meanCoverage;
  const full = energy(0xff);
  expect(full).toBeGreaterThan(0);
  const dimMask = eye === "left" ? 0x0f : 0xf0;
  const expected = fullBandEyeResponse(eye === "left" ? 5.3 : -5.3, "whiteFlashlight")
    .reduce((sum, weight, i) => sum + ((dimMask & (1 << i)) ? weight : 0), 0);
  expect(energy(dimMask) / full).toBeCloseTo(expected, 6);
  expect(energy(dimMask ^ 0xff) / full).toBeCloseTo(1 - expected, 6);
  expect(energy(0)).toBe(0);
});

test("a layer behind a masked face remains visible when that face is absent", () => {
  const back = { ...logo, zOffsetMm: -5, spectralTint: "crimson" as const };
  const top = { ...logo, id: "front", zOffsetMm: 5 };
  const preview = (mask: number) => composeStudioPreviewField(
    { ...doc, layers: [back, { ...top, stereoViewMask: mask }] }, 3.5, previewBins,
  );
  const rear = preview(0), front = preview(0xff), mixed = preview(0x0f);
  const faint = fullBandEyeResponse(5.3, "whiteFlashlight").slice(0, 4).reduce((a, b) => a + b);
  const pixel = front.field.findIndex((v, i) => v > 0.1 && rear.field[i] > 0.1 && front.depthMap[i] > rear.depthMap[i]);
  expect(pixel).toBeGreaterThanOrEqual(0);
  expect(mixed.field[pixel]).toBeCloseTo(rear.field[pixel] * (1 - faint) + front.field[pixel] * faint, 6);
  expect(mixed.tintMap[pixel]).toEqual(rear.tintMap[pixel]);
  expect(mixed.depthMap[pixel]).toEqual(rear.depthMap[pixel]);
});

test("preview cache separates illuminants and skips static corrections for motion", () => {
  const masked = { ...doc, layers: [{ ...logo, stereoViewMask: 0x0f }] };
  const white = composeStudioPreviewField(masked, 5.3, previewBins);
  const phone = composeStudioPreviewField(masked, 5.3, { ...previewBins, illuminant: "phoneLED" });
  expect(white.meanCoverage).not.toBeCloseTo(phone.meanCoverage, 5);
  const unbalanced = composeStudioField(masked, { ...previewBins, staticStereo: false, viewTiltDeg: 5.3 });
  for (const mode of ["tiltFlipbook", "turntable"] as const) {
    const preview = composeStudioPreviewField(masked, 5.3, { ...previewBins, mode });
    expect(preview.meanCoverage).toBeGreaterThan(white.meanCoverage);
    expect(preview.field.every((value, i) => value === unbalanced.field[i])).toBe(true);
  }
  expect(composeStudioPreviewField(masked, 5.3, previewBins)).toBe(white);
});
