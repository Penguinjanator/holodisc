import { test, expect } from "vitest";
import { bdGeometry, matchMediaId, parseStock } from "./bdStock";
import { placeBdCluster } from "./bdPlacement";
import { buildIsoImage, planIso } from "./isoWriter";
import { applyScrambler, buildDataFrame } from "./channel";
import { projectMultiviewField, starMesh } from "./multiview";
import { CLUSTERS_PER_LAYER, FIRST_LAYER0_PSN } from "./params";

test("stock suggestions require manufacturer and type, including the two reported IDs", () => {
  for (const id of ["CMCMAG/BA5/0", "cmcmag-ba5", "CMC MAG BA5", "CMC MAG BA5/0"])
    expect(matchMediaId(id)).toBe("cmcmagBA5");
  expect(matchMediaId("VERBAT IMf")).toBe("verbatimHTL");
  expect(matchMediaId("MKM 003")).toBe("verbatimMKM");
  expect(matchMediaId("RITEK BR3")).toBe("ritekHTL");
  for (const id of ["VERBAT IMe", "VERBAT", "CMCMAG BA3", "NOTCMCMAG BA5", "RITEK", ""])
    expect(matchMediaId(id)).toBeNull();
});

test("stock and trim reproduce the native full-layer endpoints and signed drift", () => {
  const base = bdGeometry("cmcmagBA5");
  expect(base.pitchMm * 1000).toBeCloseTo(0.31991084223, 10);
  const plan = planIso({ mode: "hologram", bdStock: "cmcmagBA5", clusters: CLUSTERS_PER_LAYER });
  expect(plan.coveredRadiusMm[0]).toBe(23.986982);
  expect(plan.hologramRegion.rEndMm).toBeCloseTo(57.9879, 7);
  for (const shear of [-60, -3, 20, 60]) {
    const g = bdGeometry("cmcmagBA5", shear);
    const angle = (r: number) => -(g.radiusAtArc(base.arcLengthAtRadius(r)).radiusMm - g.r0) / g.b;
    expect(angle(45) - angle(35) + 10 / base.b).toBeCloseTo(-0.25 * Math.tan((shear * Math.PI) / 180), 6);
  }
  expect(() => bdGeometry("standard", NaN)).toThrow();
});

test("a narrow radial bar survives sector scrambling and physical interleaving", () => {
  const projected = projectMultiviewField(starMesh(), { views: 8, radialBins: 16, angularBins: 256 });
  const field = {
    ...projected,
    cell: {
      ...projected.cell,
      carrier: { ...projected.cell.carrier, bytes: [0x9e, 0x44] },
      filler: { ...projected.cell.filler, bytes: [0x09] },
    },
  };
  // An off-axis 1/64-turn bar distinguishes clockwise from mirrored placement.
  for (let i = 0; i < field.field.length; i++) field.field[i] = i % 256 >= 60 && i % 256 < 64 ? 1 : 0;
  const g = bdGeometry("cmcmagBA5", -3);
  const image = buildIsoImage({
    mode: "hologram",
    field,
    clusters: 8,
    bdStock: "cmcmagBA5",
    spiralShearTrimDeg: -3,
  });
  const direct = new Uint8Array(65536);
  let lit = 0,
    dark = 0;
  for (const cluster of [1, 2, 3, 4, 5, 6, 7, 150000, 381855]) {
    if (cluster < 8) {
      for (let sector = 0; sector < 32; sector++) {
        const lba = cluster * 32 + sector;
        direct.set(
          applyScrambler(
            buildDataFrame(image.subarray(lba * 2048, (lba + 1) * 2048)),
            FIRST_LAYER0_PSN + lba,
          ).subarray(0, 2048),
          sector * 2048,
        );
      }
    } else placeBdCluster(direct, cluster, g, field, true, g.r0, 57.9879, 0);
    // Walk the physical frames in order and independently undo the column rotation.
    for (let frame = 0; frame < 432; frame++) {
      const row = frame >> 1;
      const arc = cluster * g.clusterLengthMm + (2760 + frame * 1932 + 30 + 951) * 0.0000745;
      const a = g.locateArc(arc).thetaRad;
      const bin = Math.floor((1 - a / (2 * Math.PI)) * 256) % 256;
      const bright = bin >= 60 && bin < 64;
      for (let col = 0; col < 152; col += 13) {
        const serial = (((col + row * 3) % 152) * 2 + (frame & 1)) * 216 + row;
        if (serial % 2052 >= 2048) continue;
        const index = Math.floor(serial / 2052) * 2048 + (serial % 2052);
        expect(direct[index]).toBe(bright ? (col % 2 ? 0x44 : 0x9e) : 0x09);
        if (bright) lit++;
        else dark++;
      }
    }
  }
  expect(lit).toBeGreaterThan(0);
  expect(dark).toBeGreaterThan(lit);
});

test("contrast controls form five contiguous single-byte bands after scrambling", () => {
  const options = { mode: "calibration", contrastRings: true, clusters: 20 } as const;
  const image = buildIsoImage(options);
  const bands = planIso(options).bands;
  expect(bands.map((b) => b.pattern.bytes)).toEqual([[0xaa], [0x44], [0x11], [0x09], [0x9e]]);
  for (const band of bands) {
    for (const lba of [band.firstLba + 31, band.firstLba + band.clusterCount * 32 - 1]) {
      const raw = image.subarray(lba * 2048, (lba + 1) * 2048);
      const decoded = applyScrambler(buildDataFrame(raw), FIRST_LAYER0_PSN + lba);
      expect(decoded.subarray(0, 2048).every((v) => v === band.pattern.bytes[0])).toBe(true);
    }
  }
});

test("the IMe stamper is opt-in and matches its measured full-disc endpoints", () => {
  expect(matchMediaId("VERBAT-IMe-000")).toBeNull();
  for (const stock of ["verbatIMeBX6A031", "23.985465,57.972866"]) {
    const geometry = bdGeometry(parseStock(stock));
    expect(geometry.r0).toBe(23.985465);
    expect(geometry.radiusAfterClusters(CLUSTERS_PER_LAYER)).toBeCloseTo(57.972866, 7);
    expect(geometry.pitchMm * 1000).toBeCloseTo(0.31971910, 6);
  }
  for (const bad of ["VERBAT IMe", "23,58", "24,58.11", "24,NaN", "24,58,58", "24, 58", "24,58.0000000001", "2.4e1,58"])
    expect(() => parseStock(bad)).toThrow();
});
