import { expect, test } from "vitest";
import { targetView, eyeDistance, projectCoordinate } from "./fullParallax";

const triangle = (z: number) => ({ triPositions: Float32Array.of(32, 0, z, 45, 0, z, 32, 12, z) });
test("a point behind the disc shifts 3.48 mm between pupils separated by 65 mm", () => {
  const angle = (Math.atan(32.5 / eyeDistance) * 180) / Math.PI;
  expect(projectCoordinate(0, -30, angle) - projectCoordinate(0, -30, -angle)).toBeCloseTo(3.48, 2);
});
test("finite perspective moves occluding geometry independently on both axes", () => {
  const sample = (h: number, v: number, z = 10) => targetView([triangle(z)], h, v, 1, 32, 0)[0];
  expect(sample(0, 0, 0)).toBeGreaterThan(0);
  expect(sample(8, 8, 0)).toEqual(sample(-8, -8, 0));
  expect(sample(8, 8)).toBeGreaterThan(0);
  expect(sample(-8, 8)).toBe(0);
  expect(sample(8, -8)).toBe(0);
  expect(targetView([triangle(10)], 0, 0, 1, 0, 0)[0]).toBe(0);
  expect(() => targetView([], 9, 0, 100)).toThrow();
});
