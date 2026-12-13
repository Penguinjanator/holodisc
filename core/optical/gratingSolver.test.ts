import { computeCarrierLibrary } from "./carrierReference";
import { describe, expect, it } from "vitest";
import { brightCarrier, carrierLibrary, darkFieldCarrier, generateCarrierStream, presetCarrierProfiles, solveGratingCell } from "./gratingSolver";

describe("grating solver", () => {
  it("profiles every preset carrier", () => {
    const presets = presetCarrierProfiles();
    expect(presets).toHaveLength(7);
    for (const p of presets) {
      expect(p.periodUm).toBeGreaterThan(0.25);
      expect(p.escapingFraction).toBeGreaterThanOrEqual(0);
      expect(p.escapingFraction).toBeLessThanOrEqual(1);
    }
    expect(carrierLibrary().length).toBeGreaterThan(presets.length);
  });

  it("picks a dense TIR-black dark field and a long bright carrier", () => {
    const dark = darkFieldCarrier();
    const bright = brightCarrier();
    expect(dark.escapingFraction).toBeLessThan(0.2);
    expect(bright.periodUm).toBeGreaterThan(dark.periodUm * 2);
  });

  it("solves cells to the nearest clean period", () => {
    const cell = solveGratingCell({ targetPeriodUm: 0.9, brilliance: 0.8 });
    expect(Math.abs(cell.periodErrorUm)).toBeLessThan(0.05);
    expect(cell.duty).toBeCloseTo(0.8);
    expect(cell.plusOneAngleDeg).not.toBeNull();
    const dark = solveGratingCell({ targetPeriodUm: 0.9, brilliance: 1, dark: true });
    expect(dark.duty).toBe(0);
    expect(dark.plusOneAngleDeg).toBeNull();
  });

  it("streams carrier and filler bytes by duty", () => {
    const on = solveGratingCell({ targetPeriodUm: 0.9, brilliance: 1 });
    const off = solveGratingCell({ targetPeriodUm: 0.9, brilliance: 0 });
    const half = solveGratingCell({ targetPeriodUm: 0.9, brilliance: 0.5 });
    const stream = generateCarrierStream([on, off, half], 256);
    expect(stream.length).toBe(768);
    expect(stream.subarray(0, 256).every((b) => on.carrier.bytes.includes(b))).toBe(true);
    expect(stream.subarray(256, 512).every((b) => off.filler.bytes.includes(b))).toBe(true);
    const mid = Array.from(stream.subarray(512));
    expect(mid.some((b) => half.carrier.bytes.includes(b))).toBe(true);
    expect(mid.some((b) => half.filler.bytes.includes(b))).toBe(true);
  });
});

it("keeps all cached colours, waveforms and carrier choices in sync with the physical model", () => {
  const actual = carrierLibrary();
  const expected = computeCarrierLibrary();
  expect(actual).toHaveLength(expected.length);
  expected.forEach(({ escapingFraction, tirFraction, ...rest }, index) => {
    expect(actual[index]).toEqual({
      ...rest,
      escapingFraction: expect.closeTo(escapingFraction, 11),
      tirFraction: expect.closeTo(tirFraction, 11),
    });
  });
});
