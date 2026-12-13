import { expect, test } from "vitest";
import { FULL_BAND_VIEW_ANGLES_DEG, fullBandEyeResponse } from "./opticalParity";
import { viewingInstructionFor } from "./studioTypes";
import { createDocumentFromTemplate, stereoEyePreviewTiltDeg, STEREO_EYE_HALF_ANGLE_DEG } from "./studioEngine";
import { rasterizePlacedMeshesForView, usesFullBandLighting, type PlacedMeshMm } from "./stereoProjector";

const doc = createDocumentFromTemplate("blank");

// An extruded wall on the 12 o'clock radius, or on the 3 o'clock radius in
// a rotated local frame. Opposite views expose the same area of either side.
function wall(side: number, turned: boolean): PlacedMeshMm {
  const local = (x: number, y: number, z: number) => turned ? [y, -x, z] : [x, y, z];
  const a = local(4 * side, 36, -3), b = local(4 * side, 45, -3);
  const c = local(4 * side, 45, 3), d = local(4 * side, 36, 3);
  return {
    triPositions: new Float32Array([...a, ...b, ...c, ...c, ...d, ...a]),
    triNormals: new Float32Array(Array(6).fill(local(side, 0, 0)).flat()),
    triCount: 2, tintCode: 3, isText: false, stereoViewMask: 0xff,
    instanceAxis: turned ? [0, -1] : [1, 0],
  };
}

test.each(["uprightTopArc", "sectorUpright", "tangential"] as const)(
  "%s keeps opposite sidewalls equally bright in their own local frame", mode => {
    const turned = mode === "tangential";
    const sample = (tilt: number, balance: boolean) => {
      const mesh = wall(-Math.sign(tilt), turned);
      const frame = rasterizePlacedMeshesForView([mesh], 256, tilt, 53, 225, mode, 6, 1.6, 0, balance);
      const lit = frame.shade.filter(v => v > 0);
      expect(lit.length).toBeGreaterThan(0);
      return { area: lit.length, mean: lit.reduce((a, b) => a + b, 0) / lit.length };
    };
    for (const angle of FULL_BAND_VIEW_ANGLES_DEG.slice(4)) {
      const a = sample(angle, true), b = sample(-angle, true);
      expect(a.area).toEqual(b.area);
      expect(a.mean / b.mean).toBeCloseTo(1, 4);
      const primary = sample(angle, false), opposite = sample(-angle, false);
      expect(a.area).toEqual(primary.area);
      expect(a.mean).toBeCloseTo((primary.mean + opposite.mean) / 2, 5);
      if (angle > 10) expect(Math.max(primary.mean, opposite.mean) / Math.min(primary.mean, opposite.mean)).toBeGreaterThan(1.9);
    }
  },
);

test("Prism Motion keeps its directional highlights alongside balanced static layers", () => {
  const pose = wall(-1, false);
  pose.tintCode = 8; // prismMotion
  pose.stereoViewMask = 1;
  const solid = wall(-1, true);
  const render = (balanced: boolean) =>
    rasterizePlacedMeshesForView([pose, solid], 256, 15.75, 53, 225, "tangential", 6, 1.6, 0, balanced);
  const before = render(false), after = render(true);
  expect(before.owner.some(i => i === 0)).toBe(true);
  expect(after.shade.every((x, i) => before.owner[i] !== 0 || x === before.shade[i])).toBe(true);
  expect(after.shade.some((x, i) => before.owner[i] === 1 && x !== before.shade[i])).toBe(true);
});

test("balanced lighting preserves geometry, masks, tint and front-facing directional light", () => {
  const mesh = wall(-1, false);
  mesh.stereoViewMask = 1;
  const render = (balanced: boolean, v = 0) =>
    rasterizePlacedMeshesForView([mesh], 96, 15.75, 53, 225, "uprightTopArc", 6, 1.6, v, balanced);
  const a = render(false), b = render(true);
  for (const key of ["depth", "owner", "tint"] as const) {
    expect(a[key].every((x, i) => x === b[key][i])).toBe(true);
  }
  expect(b.shade.some((x, i) => x !== a.shade[i])).toBe(true);
  expect(render(true, 1).owner.every(i => i === 255)).toBe(true);
  mesh.triNormals.set(Array(6).fill([0, 0, 1]).flat());
  const front = render(false), balancedFront = render(true);
  expect(balancedFront.shade.every((x, i) => x === front.shade[i])).toBe(true);
  expect(usesFullBandLighting(doc)).toBe(true);
  expect(usesFullBandLighting({ ...doc, format: "dvdr" })).toBe(false);
  expect(usesFullBandLighting({ ...doc, renderStyle: "sculpted3D" })).toBe(false);
  expect(usesFullBandLighting({ ...doc, stereoViewPreset: "narrowband532" })).toBe(false);
});

test.each(["whiteFlashlight", "phoneLED"] as const)(
  "%s centers the effective poses without widening physical eye spacing", light => {
    expect(STEREO_EYE_HALF_ANGLE_DEG).toBe(5.3);
    const left = stereoEyePreviewTiltDeg("left", "continuousFullBand8", light);
    const right = stereoEyePreviewTiltDeg("right", "continuousFullBand8", light);
    expect(left).toBeCloseTo(light === "whiteFlashlight" ? 3.51 : 3.23, 1);
    expect(right).toBeCloseTo(light === "whiteFlashlight" ? -3.51 : -3.17, 1);
    expect(Math.abs((left + right) / 2)).toBeLessThan(0.05);
    for (const eye of [-5.3, 5.3]) {
      const row = fullBandEyeResponse(eye, light);
      expect(row).toHaveLength(8);
      expect(row.reduce((a, b) => a + b, 0)).toBeCloseTo(1, 6);
      expect(row.slice(eye < 0 ? 4 : 0, eye < 0 ? 8 : 4).reduce((a, b) => a + b, 0)).toBeLessThan(0.05);
    }
    expect(stereoEyePreviewTiltDeg("center", "continuousFullBand8", light)).toBe(0);
    expect(stereoEyePreviewTiltDeg("left", "ultraBrightPair", light)).toBe(6);
    expect(stereoEyePreviewTiltDeg("right", "balancedStereo4", light)).toBe(-4);
    expect(stereoEyePreviewTiltDeg("left", "narrowband532", light)).toBe(2);
  },
);


test("the viewing guide follows the selected media and actual preset", () => {
  expect(viewingInstructionFor(doc)).toContain("55°");
  expect(viewingInstructionFor(doc, "tiltFlipbook")).not.toContain("55°");
  expect(viewingInstructionFor(doc, "turntable")).not.toContain("55°");
  expect(viewingInstructionFor({ ...doc, stereoViewPreset: "ultraBrightPair" })).toContain("40°");
  expect(viewingInstructionFor({ ...doc, stereoViewPreset: "balancedStereo4" })).not.toContain("55°");
  expect(viewingInstructionFor({ ...doc, stereoViewPreset: "narrowband532" })).toContain("532 nm");
  expect(viewingInstructionFor({ ...doc, format: "dvdr" })).not.toContain("55°");
});
