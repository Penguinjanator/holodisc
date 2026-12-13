import { targetView } from "@holodisc/optical/fullParallax";
import { placeModelLayersMm } from "./stereoProjector";

import { readFileSync, existsSync } from "node:fs";
import { resolve, join } from "node:path";
import { expect, test } from "vitest";
import { decodeHdm1Mesh } from "./starterMeshes";
import { composeStudioField, createDocumentFromTemplate, createShapeLayer } from "./studioEngine";
import { buildOpticalLutPayload } from "./opticalParity";
import { fitParallax } from "./parallax";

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
  const placed = placeModelLayersMm(doc, () => customMesh, true);
  const corners = [
    [-8, 0],
    [8, 0],
    [0, -8],
    [0, 8],
  ].map(([h, v]) => targetView(placed, h, v, 1, 39, 39)[0]);
  expect(corners.map(Boolean)).toEqual([true, false, true, false]);
});
