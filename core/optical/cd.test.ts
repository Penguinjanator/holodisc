import { describe, expect, it } from "vitest";
import { CD_CLUSTERS, CD_GEOMETRY, createCdGeometry, writeCdPayload } from "./cd";
import { BYTES_PER_SECTOR, PAYLOAD_BYTES_PER_CLUSTER, SECTORS_PER_CLUSTER } from "./params";

describe("CD recorder phase", () => {
  const f1Positions = [0, 1, 8, 9, 16, 17, 2, 3, 10, 11, 18, 19, 4, 5, 12, 13, 20, 21, 6, 7, 14, 15, 22, 23];
  const delays = [3, 6, 11, 14, 19, 22, 27, 30, 35, 38, 43, 46, 65, 68, 73, 76, 81, 84, 89, 92, 97, 100, 105, 108];
  const sequence = new Uint8Array(2340 * 8);
  sequence[0] = 1;
  for (let i = 15; i < sequence.length; i++) sequence[i] = sequence[i - 15] ^ sequence[i - 14];
  const scramble = (byte: number) => sequence.subarray(byte * 8, byte * 8 + 8)
    .reduce((mask, bit, index) => mask | (bit << index), 0);

  it.each([0, 1, 2, 3, 4, 5])("recovers every target frame at phase %i", (phase) => {
    const target = Uint8Array.from({ length: 32 * 98 + 108 }, (_, frame) => (frame * 23) % 256);
    const cluster = new Uint8Array(PAYLOAD_BYTES_PER_CLUSTER);
    const recovered = new Set<number>();
    for (let sector = 28; sector < 32; sector++) {
      writeCdPayload(target, sector, cluster, phase);
      const raw = new Array<number | undefined>(2352 + 24);
      for (let byte = 0; byte < BYTES_PER_SECTOR; byte++) {
        raw[4 * phase + 16 + byte] = cluster[sector * BYTES_PER_SECTOR + byte] ^ scramble(byte + 4);
      }
      for (let base = 0; base < raw.length; base += 24) {
        for (let byte = base; byte < base + 24; byte += 2) {
          [raw[byte], raw[byte + 1]] = [raw[byte + 1], raw[byte]];
        }
        for (let i = 0; i < f1Positions.length; i++) {
          const value = raw[base + f1Positions[i]];
          if (value === undefined) continue;
          const frame = sector * 98 + base / 24 + delays[i];
          const key = frame * 32 + (i < 12 ? i : i + 4);
          expect(value).toBe(target[frame]);
          expect(recovered.has(key)).toBe(false);
          recovered.add(key);
        }
      }
    }
    expect(recovered.size).toBe(4 * BYTES_PER_SECTOR);
    expect([...recovered].some((key) => key >= 32 * 98 * 32)).toBe(true);
  });

  it("uses phase 0 by default and rejects an out-of-range phase", () => {
    expect(CD_GEOMETRY.recorderPhase).toBe(0);
    expect(() => createCdGeometry({ recorderPhase: 6 })).toThrow(RangeError);
  });
});

describe("CD spiral calibration", () => {
  it.each([
    { trackPitchUm: 1.6 },
    { trackPitchUm: 1.52, sectorTrackLengthMm: 17.8 },
    { trackPitchUm: 1.68, sectorTrackLengthMm: 16.4 },
  ])("has no relative turn drift across the band at $trackPitchUm µm", (calibration) => {
    const geometry = calibration.sectorTrackLengthMm === undefined
      ? CD_GEOMETRY
      : createCdGeometry(calibration);
    const pitchMm = calibration.trackPitchUm / 1000;
    const length = calibration.sectorTrackLengthMm ??
      Math.PI * (58 ** 2 - 25 ** 2) / (CD_CLUSTERS * SECTORS_PER_CLUSTER * pitchMm);
    expect(geometry.sectorLengthMm).toBeCloseTo(length, 12);
    const offsets = [35, 40, 45].map((radiusMm) => {
      const arc = Math.PI * (radiusMm ** 2 - 25 ** 2) / pitchMm;
      const frame = Math.floor(arc * 98 / length);
      const sampledArc = (frame + 0.5) * length / 98;
      const expectedRadius = Math.sqrt(25 ** 2 + pitchMm * sampledArc / Math.PI);
      const actual = geometry.locateFrame(frame);
      expect(actual.radiusMm).toBeCloseTo(expectedRadius, 12);
      return actual.thetaRad / (2 * Math.PI) + (expectedRadius - 25) / pitchMm;
    });
    for (const offset of offsets) expect(Math.abs(offset)).toBeLessThan(1e-10);
    expect(Math.abs(offsets[2] - offsets[0])).toBeLessThan(1e-10);
  });
});
