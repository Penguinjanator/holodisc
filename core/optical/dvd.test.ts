import { describe, expect, it } from "vitest";
import { buildIsoImage, parseIso, planIso } from "./isoWriter";
import { modelMesh, projectMultiviewField } from "./multiview";
import {
  DVD_BYTES_PER_SECTOR,
  DVD_CHUNK_BYTES,
  DVD_CLUSTERS_PER_LAYER,
  DVD_ECC_BLOCKS_PER_LAYER,
  DVD_FIRST_LAYER0_PSN,
  DVD_GEOMETRY,
  DVD_INNER_RADIUS_MM,
  DVD_OUTER_RADIUS_MM,
  DVD_SCRAMBLER_PRESETS,
  dvdPresetKeystream,
  dvdScramblerPresetIndex,
  dvdScramblerStep,
  dvdSectorKeystream,
  fillDvdArtworkSector,
  invertDvdSectorScramblerInto,
  quantizeDvdBrightness,
} from "./dvd";

describe("ECMA-267 DVD-R / DVD+R channel & spiral geometry", () => {
  it("applies the dark cutoff before 8-bit rounding, like Smart Trim", () => {
    const dim = (13 / 255) * (0.25 + 0.75 * 245 / 255);
    expect(Math.round(dim * 255)).toBe(13);
    expect(quantizeDvdBrightness(dim)).toBe(0);
    expect(quantizeDvdBrightness(0.05)).toBe(13);
    expect(quantizeDvdBrightness(1)).toBe(255);
  });

  it("uses the DVD brightness ladder across each sector, including the first after the header", () => {
    const base = projectMultiviewField(modelMesh("star"), { views: 1, radialBins: 16, angularBins: 32 });
    const levels = [0, 12, 13, 25, 76, 77, 102, 127, 128, 153, 178, 179, 204, 229, 230, 255];
    const expected = [0, 0, 1, 1, 1, 0x11, 0x11, 0x11, 0x33, 0x33, 0x33, 0x55, 0x55, 0x55, 0xaa, 0xaa];
    // Fit sixteen radial rows into one sector, as in the native DVD stream fixture.
    for (const lba of [0, 32, 48]) {
      const field = {
        ...base, angularBins: 1, radialBins: 16, field: Float32Array.from(levels, x => x / 255),
        rMinMm: DVD_GEOMETRY.locateSector(lba).radiusMm,
        rMaxMm: DVD_GEOMETRY.locateSector(lba + 1).radiusMm,
      };
      const bytes = buildIsoImage({ mode: "hologram", format: "dvdr", clusters: 3, field, radialMapping: "physical" });
      for (const sector of [lba, lba + 1]) {
        const key = dvdSectorKeystream(DVD_FIRST_LAYER0_PSN + sector);
        const plain = key.map((mask, i) => mask ^ bytes[sector * DVD_BYTES_PER_SECTOR + i]);
        const actual = Array.from({ length: 16 }, (_, i) => plain[i * 128]);
        expect(actual).toEqual(sector === lba ? expected : Array(16).fill(0));
        expect(plain.every((v, i) => v === actual[Math.floor(i / 128)])).toBe(true);
      }
    }
  });

  it("follows the positive DVD spiral with shear from the hub to the rim", () => {
    const data = Float32Array.from({ length: 960 }, (_, i) => i % 23 < 9 ? 1 : 0);
    const field = { angularBins: data.length, radialBins: 1, field: data };
    const target = new Uint8Array(DVD_BYTES_PER_SECTOR);
    const outer = DVD_GEOMETRY.radiusAfterClusters(DVD_CLUSTERS_PER_LAYER);
    for (const lba of [32, 65535, 65536, 1_100_000, DVD_CLUSTERS_PER_LAYER * 32 - 1]) {
      for (const shear of [-Math.PI / 6, 0, Math.PI / 6]) {
        fillDvdArtworkSector(target, lba, 24, outer, shear, field);
        for (let i = 0; i < 16; i++) {
          const arc = (lba + (i + 0.5) / 16) * DVD_GEOMETRY.sectorLengthMm;
          const r = DVD_GEOMETRY.arcLengthToRadius(arc);
          const theta = (r - 24) / DVD_GEOMETRY.b + shear * ((r - 24) / (outer - 24));
          const col = Math.floor(((theta / (2 * Math.PI)) % 1) * data.length);
          expect(target[i * DVD_CHUNK_BYTES]).toBe(data[col] ? 0xaa : 0);
        }
      }
    }
  });

  it("applies the spiral adjustment to exported DVD artwork without changing ISO descriptors", () => {
    const field = projectMultiviewField(modelMesh("star"), { views: 8, radialBins: 16, angularBins: 64 });
    for (let i = 0; i < field.field.length; i++) field.field[i] = i % 64 < 19 ? 1 : 0;
    const build = (spiralShearTrimDeg: number) => buildIsoImage({
      mode: "hologram", format: "dvdr", field, clusters: 3, spiralShearTrimDeg, createdAt: new Date(0),
    });
    const left = build(-30), right = build(30);
    expect(left.subarray(16 * 2048, 21 * 2048)).toEqual(right.subarray(16 * 2048, 21 * 2048));
    expect(left.subarray(65536).some((b, i) => b !== right[65536 + i])).toBe(true);
  });

  it("matches all 16 ECMA-267 Table 3 15-bit LFSR preset seeds exactly", () => {
    let state = 0x0001;
    for (let preset = 0; preset < 16; preset++) {
      expect(state).toBe(DVD_SCRAMBLER_PRESETS[preset]);
      for (let bit = 0; bit < DVD_BYTES_PER_SECTOR * 8; bit++) {
        state = dvdScramblerStep(state);
      }
    }
  });

  it("cycles preset index every 16 sectors (1 ECC block) starting from PSN 0x030000", () => {
    expect(dvdScramblerPresetIndex(DVD_FIRST_LAYER0_PSN)).toBe(0);
    expect(dvdScramblerPresetIndex(DVD_FIRST_LAYER0_PSN + 15)).toBe(0);
    expect(dvdScramblerPresetIndex(DVD_FIRST_LAYER0_PSN + 16)).toBe(1);
    expect(dvdScramblerPresetIndex(DVD_FIRST_LAYER0_PSN + 256)).toBe(0);
    expect(dvdSectorKeystream(DVD_FIRST_LAYER0_PSN)).toEqual(dvdPresetKeystream(0));
  });

  it("inverts the DVD scrambler losslessly via XOR", () => {
    const carrier = new Uint8Array([0xaa]);
    const psn = DVD_FIRST_LAYER0_PSN + 32;
    const preScrambled = new Uint8Array(DVD_BYTES_PER_SECTOR);
    invertDvdSectorScramblerInto(carrier, psn, preScrambled);

    const key = dvdSectorKeystream(psn);
    for (let i = 0; i < DVD_BYTES_PER_SECTOR; i++) {
      expect(preScrambled[i] ^ key[i]).toBe(0xaa);
    }
  });

  it("maps 4.7 GB single-layer DVD-R spiral cleanly from 24.0 mm to ~58.0 mm", () => {
    expect(DVD_GEOMETRY.radiusAfterClusters(0)).toBeCloseTo(DVD_INNER_RADIUS_MM, 6);
    const outer = DVD_GEOMETRY.radiusAfterClusters(DVD_CLUSTERS_PER_LAYER);
    expect(outer).toBeGreaterThan(DVD_OUTER_RADIUS_MM - 0.15);
    expect(outer).toBeLessThan(DVD_OUTER_RADIUS_MM + 0.15);
    expect(DVD_GEOMETRY.radiusAfterEccBlocks(DVD_ECC_BLOCKS_PER_LAYER)).toBeCloseTo(outer, 6);
  });

  it("builds a valid ISO-9660 DVD-R hologram image with 0x030000 PSN base and ECMA-267 scrambling", () => {
    const field = projectMultiviewField(modelMesh("star"), { views: 8, radialBins: 16, angularBins: 32 });
    const plan = planIso({ mode: "hologram", format: "dvdr", clusters: 8, volumeId: "DVD_TEST" });
    expect(plan.format).toBe("dvdr");
    expect(plan.psnStart).toBe(DVD_FIRST_LAYER0_PSN);

    const image = buildIsoImage({ mode: "hologram", format: "dvdr", clusters: 8, field, volumeId: "DVD_TEST" });
    const parsed = parseIso(image);
    expect(parsed.volumeId).toBe("DVD_TEST");
    expect(parsed.volumeSpaceSize).toBe(8 * 32);

    // LBA 32 is dark on this star. Check the actual stars as well as the surrounding background.
    const seen = new Set<number>();
    for (let lba = 32; lba < parsed.volumeSpaceSize; lba++) {
      const key = dvdSectorKeystream(DVD_FIRST_LAYER0_PSN + lba);
      for (let i = 0; i < DVD_BYTES_PER_SECTOR; i++) {
        const byte = image[lba * DVD_BYTES_PER_SECTOR + i] ^ key[i];
        if (lba === 32 && byte !== 0) throw new Error("Non-DVD filler in dark sector");
        seen.add(byte);
      }
    }
    expect(seen).toContain(0);
    expect(seen.size).toBeGreaterThan(1);
    expect([...seen].every(byte => [0, 1, 0x11, 0x33, 0x55, 0xaa].includes(byte))).toBe(true);
  });
});
