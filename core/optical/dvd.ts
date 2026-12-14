/**
 * ECMA-267 / ISO/IEC 16448 single-layer 4.7 GB DVD-R / DVD+R physical constants,
 * Archimedean spiral geometry, exact 15-bit LFSR data-frame scrambler (and XOR inverse),
 * and EFMPlus optical contrast / diffraction carrier ladder.
 */

export type DiscFormat = "bdr" | "dvdr" | "cdr700";

export const DVD_INNER_RADIUS_MM = 24.0;
export const DVD_OUTER_RADIUS_MM = 58.0;
export const DVD_TRACK_PITCH_UM = 0.74;
export const DVD_CHANNEL_BIT_LENGTH_NM = 133.333_333_333_333_34;
export const DVD_BYTES_PER_SECTOR = 2048;
export const DVD_SECTORS_PER_ECC_BLOCK = 16;
export const DVD_PAYLOAD_BYTES_PER_ECC_BLOCK = DVD_BYTES_PER_SECTOR * DVD_SECTORS_PER_ECC_BLOCK; // 32 KiB
/** Paired 64 KiB cluster = 2 exact 16-sector DVD ECC blocks (matches BD-R streaming chunk size). */
export const DVD_SECTORS_PER_CLUSTER_PAIR = 32;
export const DVD_SECTORS_PER_LAYER = 2_295_104;
export const DVD_ECC_BLOCKS_PER_LAYER = DVD_SECTORS_PER_LAYER / DVD_SECTORS_PER_ECC_BLOCK; // 143,444
export const DVD_CLUSTERS_PER_LAYER = DVD_SECTORS_PER_LAYER / DVD_SECTORS_PER_CLUSTER_PAIR; // 71,722
export const DVD_FIRST_LAYER0_PSN = 0x03_0000;
/** 26 sync frames/sector × (32 sync + 91×16 data channel bits) × 16 sectors/ECC block. */
export const DVD_CHANNEL_BITS_PER_ECC_BLOCK = 619_008;
export const DVD_CHANNEL_BITS_PER_CLUSTER_PAIR = DVD_CHANNEL_BITS_PER_ECC_BLOCK * 2;
export const DVD_ECC_BLOCK_TRACK_LENGTH_MM = DVD_CHANNEL_BITS_PER_ECC_BLOCK * DVD_CHANNEL_BIT_LENGTH_NM * 1e-6;
export const DVD_CLUSTER_PAIR_TRACK_LENGTH_MM = DVD_ECC_BLOCK_TRACK_LENGTH_MM * 2;
export const DVD_ONE_X_KBS = 1385;

/**
 * Official ECMA-267 §13.3 Table 3 initial 15-bit LFSR preset seeds (indexed by
 * Data Frame ID bits b7..b4, i.e. `(psn >> 4) & 0x0F`).
 */
export const DVD_SCRAMBLER_PRESETS: readonly number[] = [
  0x0001, 0x5500, 0x0002, 0x2a00,
  0x0004, 0x5400, 0x0008, 0x2800,
  0x0010, 0x5000, 0x0020, 0x2001,
  0x0040, 0x4002, 0x0080, 0x0005,
];

/** One ECMA-267 15-bit LFSR step: x^15 + x^11 + 1 (`fb = r14 ^ r10`, shift left). */
export function dvdScramblerStep(state: number): number {
  const fb = ((state >>> 14) ^ (state >>> 10)) & 1;
  return ((state << 1) | fb) & 0x7fff;
}

export function dvdScramblerPresetIndex(psn: number): number {
  return (psn >>> 4) & 0x0f;
}

/** Generate the 2048-byte ECMA-267 scrambling keystream for a given preset index (0..15). */
export function dvdPresetKeystream(presetIndex: number): Uint8Array {
  let state = DVD_SCRAMBLER_PRESETS[presetIndex & 0x0f];
  const out = new Uint8Array(DVD_BYTES_PER_SECTOR);
  for (let i = 0; i < DVD_BYTES_PER_SECTOR; i++) {
    out[i] = state & 0xff;
    for (let b = 0; b < 8; b++) {
      state = dvdScramblerStep(state);
    }
  }
  return out;
}

const CACHED_DVD_KEYSTREAMS: readonly Uint8Array[] = Array.from({ length: 16 }, (_, idx) =>
  dvdPresetKeystream(idx),
);

/** Returns the cached 2048-byte ECMA-267 keystream for a physical sector number (PSN). */
export function dvdSectorKeystream(psn: number): Uint8Array {
  return CACHED_DVD_KEYSTREAMS[dvdScramblerPresetIndex(psn)];
}

/**
 * Invert the ECMA-267 DVD data-frame scrambler so that when the DVD writer
 * scrambles `dest`, the EFMPlus modulator receives `desiredBytes` verbatim.
 */
export function invertDvdSectorScramblerInto(
  desiredBytes: Uint8Array,
  psn: number,
  dest: Uint8Array,
  destOffset = 0,
): void {
  const key = dvdSectorKeystream(psn);
  const patternLen = desiredBytes.length;
  for (let i = 0; i < DVD_BYTES_PER_SECTOR; i++) {
    dest[destOffset + i] = desiredBytes[i % patternLen] ^ key[i];
  }
}

export interface DvdCarrierRung {
  name: string;
  byte: number;
  dominantRunT: number;
  approxPeriodUm: number;
  role: "dark" | "mid" | "bright";
}

/**
 * EFMPlus (8-to-16) carrier bytes ordered from long-run dark contrast (9T-11T)
 * to high-frequency bright tangential diffraction (3T-4T).
 */
export const DVD_CARRIER_LADDER: readonly DvdCarrierRung[] = [
  { name: "Dark 10T", byte: 0x00, dominantRunT: 10, approxPeriodUm: 2.667, role: "dark" },
  { name: "Low 8T", byte: 0x01, dominantRunT: 8, approxPeriodUm: 2.133, role: "mid" },
  { name: "Mid 6T", byte: 0x11, dominantRunT: 6, approxPeriodUm: 1.6, role: "mid" },
  { name: "Mid 5T", byte: 0x33, dominantRunT: 5, approxPeriodUm: 1.333, role: "mid" },
  { name: "Bright 4T", byte: 0x55, dominantRunT: 4, approxPeriodUm: 1.067, role: "bright" },
  { name: "Peak 3T", byte: 0xaa, dominantRunT: 3, approxPeriodUm: 0.8, role: "bright" },
];

export const DVD_DARK_FILLER_BYTE = 0x00;
export const DVD_CHUNK_BYTES = 128;

/** Apply the same dark cutoff as the preview and Smart Trim before rounding for native IPC. */
export function quantizeDvdBrightness(value: number): number {
  return value >= 0.05 ? Math.min(255, Math.round(value * 255)) : 0;
}

/** Match DVDChannel.swift and the native stream. A Blu-ray grating is not an EFMPlus pattern. */
export function dvdCarrierByte(brightness: number): number {
  if (!(brightness >= 0.05)) return DVD_DARK_FILLER_BYTE;
  const last = DVD_CARRIER_LADDER.length - 1;
  return DVD_CARRIER_LADDER[Math.min(last, Math.max(1, Math.round(brightness * last)))].byte;
}

/** Evaluate sixteen chunk centers with a single spiral inversion per sector.
 * The second-order angular advance also gives the radius change b * advance.
 * Use the real band for direct mapping and the planned band for compressed images.
 */
export function fillDvdArtworkSector(
  target: Uint8Array, lba: number, lo: number, hi: number, shearRad: number,
  field: { radialBins: number; angularBins: number; field: Float32Array },
): void {
  const { radiusMm: r, thetaRad } = DVD_GEOMETRY.locateSector(lba);
  const b = DVD_GEOMETRY.b;
  const speed2 = r * r + b * b;
  const angleStep = DVD_GEOMETRY.sectorLengthMm / (DVD_BYTES_PER_SECTOR / DVD_CHUNK_BYTES) / Math.sqrt(speed2);
  const curvature = 0.5 * b * r / speed2;
  const span = Math.max(hi - lo, 1e-9);
  const twoPi = 2 * Math.PI;
  for (let offset = 0; offset < DVD_BYTES_PER_SECTOR; offset += DVD_CHUNK_BYTES) {
    const step = (offset / DVD_CHUNK_BYTES + 0.5) * angleStep;
    const advance = step * (1 - curvature * step);
    const frac = (r - lo + b * advance) / span;
    let byte = DVD_DARK_FILLER_BYTE;
    if (frac >= 0 && frac <= 1) {
      const theta = (thetaRad + advance + shearRad * frac) % twoPi;
      const row = Math.min(field.radialBins - 1, Math.floor(frac * field.radialBins));
      const col = Math.min(field.angularBins - 1,
        Math.floor((theta < 0 ? theta + twoPi : theta) / twoPi * field.angularBins));
      const value = field.field[row * field.angularBins + col];
      // The desktop bridge transmits brightness at eight-bit precision.
      byte = dvdCarrierByte(quantizeDvdBrightness(value) / 255);
    }
    target.fill(byte, offset, offset + DVD_CHUNK_BYTES);
  }
}

/**
 * Archimedean spiral geometry for a 4.7 GB single-layer DVD-R / DVD+R
 * (`r0 = 24.0 mm`, `r1 = 58.0 mm`, `p = 0.74 um`).
 */
export class DvdTrackGeometry {
  readonly r0: number;
  readonly b: number;
  readonly pitchMm: number;
  readonly eccBlockLengthMm: number;
  readonly clusterPairLengthMm: number;
  readonly sectorLengthMm: number;
  private readonly f0: number;

  constructor(
    options: {
      innerRadiusMm?: number;
      trackPitchUm?: number;
      channelBitLengthNm?: number;
    } = {},
  ) {
    this.r0 = options.innerRadiusMm ?? DVD_INNER_RADIUS_MM;
    this.pitchMm = (options.trackPitchUm ?? DVD_TRACK_PITCH_UM) / 1000;
    this.b = this.pitchMm / (2 * Math.PI);
    const bitMm = (options.channelBitLengthNm ?? DVD_CHANNEL_BIT_LENGTH_NM) * 1e-6;
    this.eccBlockLengthMm = DVD_CHANNEL_BITS_PER_ECC_BLOCK * bitMm;
    this.clusterPairLengthMm = this.eccBlockLengthMm * 2;
    this.sectorLengthMm = this.eccBlockLengthMm / DVD_SECTORS_PER_ECC_BLOCK;
    this.f0 = DvdTrackGeometry.primitive(this.r0, this.b);
  }

  private static primitive(r: number, b: number): number {
    return (r * Math.hypot(r, b) + b * b * Math.asinh(r / b)) / (2 * b);
  }

  arcLengthToRadius(arcMm: number): number {
    if (arcMm <= 0) return this.r0;
    const target = this.f0 + arcMm;
    let r = Math.sqrt(this.r0 * this.r0 + 2 * this.b * arcMm);
    for (let i = 0; i < 6; i++) {
      const f = DvdTrackGeometry.primitive(r, this.b) - target;
      const fp = Math.hypot(r, this.b) / this.b;
      const fpp = r / (this.b * Math.hypot(r, this.b));
      const step = f / (fp - (f * fpp) / (2 * fp));
      r -= step;
      if (Math.abs(step) < 1e-12) break;
    }
    return r;
  }

  radiusAfterClusters(clusterPairs: number): number {
    return this.arcLengthToRadius(Math.max(0, clusterPairs) * this.clusterPairLengthMm);
  }

  locateSector(sectorOffset: number): {
    psn: number;
    sectorOffset: number;
    clusterIndex: number;
    arcMm: number;
    radiusMm: number;
    spiralAngleRad: number;
    thetaRad: number;
  } {
    const arcMm = Math.max(0, sectorOffset) * this.sectorLengthMm;
    const radiusMm = this.arcLengthToRadius(arcMm);
    const spiralAngleRad = (radiusMm - this.r0) / this.b;
    const twoPi = 2 * Math.PI;
    const thetaRad = ((spiralAngleRad % twoPi) + twoPi) % twoPi;
    return {
      psn: DVD_FIRST_LAYER0_PSN + sectorOffset,
      sectorOffset,
      clusterIndex: Math.floor(sectorOffset / DVD_SECTORS_PER_CLUSTER_PAIR),
      arcMm,
      radiusMm,
      spiralAngleRad,
      thetaRad,
    };
  }

  radiusAfterEccBlocks(eccBlocks: number): number {
    return this.arcLengthToRadius(Math.max(0, eccBlocks) * this.eccBlockLengthMm);
  }
}

export const DVD_GEOMETRY = new DvdTrackGeometry();
