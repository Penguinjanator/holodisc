import { expect, test } from "vitest";
import { bdGeometry } from "./bdStock";

// Opposite horizontal edges of a 2× solid-pane print. Coordinates in mm
// relative to the hub. Fit a separate line per edge so camera roll and
// perspective cannot earn credit for the radius-dependent correction.
const samples = [
  [36, 36.6, 37.1, 37.4, 37.6, 37.8, 37.8, 38.2, 38.3, 38.5, 38.9, 39.3, 40, 40.7],
  [-40.2, -39.2, -38.5, -38.1, -37.7, -37.3, -37.3, -36.8, -36.7, -36.5, -36.4, -36.1, -35.7, -35.1],
];
const xs = [-32, -28, -24, -20, -16, -12, -8, 8, 12, 16, 20, 24, 28, 32];

function residual(ys: number[], trim: number) {
  const nominal = bdGeometry("cmcmagBA5");
  const fitted = bdGeometry("cmcmagBA5", trim);
  const pts = xs.map((x, i) => {
    const y = ys[i],
      arc = nominal.arcLengthAtRadius(Math.hypot(x, y));
    const a = fitted.locateArc(arc).thetaRad - nominal.locateArc(arc).thetaRad;
    return [x * Math.cos(a) - y * Math.sin(a), x * Math.sin(a) + y * Math.cos(a)];
  });
  const mean = (v: number[]) => v.reduce((a, b) => a + b, 0) / v.length;
  const cx = mean(pts.map(([x]) => x)),
    cy = mean(pts.map(([, y]) => y));
  const m = mean(pts.map(([x, y]) => (x - cx) * (y - cy))) / mean(pts.map(([x]) => (x - cx) ** 2));
  return Math.sqrt(mean(pts.map(([x, y]) => (y - cy - m * (x - cx)) ** 2)));
}

test("the correction cancels the observed bow on both edges without changing the model", () => {
  for (const edge of samples) {
    const before = residual(edge, 0),
      after = residual(edge, -10);
    expect(before).toBeGreaterThan(0.25);
    expect(after).toBeLessThan(before * 0.5);
    expect(residual(edge, 10)).toBeGreaterThan(before);
  }
});
