import { bdGeometry, type BdStock } from "./bdStock";
import { driveTestTrims as trims, spokeHalfWidth, spokeSpacing } from "./drivePattern";
import { FrameWriter } from "./frameWriter";
import { generateIsoClusters } from "./isoWriter";
import {
  BYTES_PER_SECTOR,
  CHANNEL_BITS_PER_FRAME,
  CHANNEL_BIT_LENGTH_MM,
  CLUSTER_TRACK_LENGTH_MM,
  FIRST_LAYER0_PSN,
  FRAME_DATA_CHANNEL_BITS,
  FRAME_SYNC_CHANNEL_BITS,
  PAYLOAD_BYTES_PER_CLUSTER,
  RUN_IN_CHANNEL_BITS,
  SECTORS_PER_CLUSTER,
} from "./params";

export const driveTestClusters = 131072; // 8 GiB. Long spokes distinguish small changes in lean.
export { trims };
const rings = [0xaa, 0x44, 0x11, 0x09, 0x9e];
const frames = 432;
const frameLength = CHANNEL_BITS_PER_FRAME * CHANNEL_BIT_LENGTH_MM;
const offsets = Float64Array.from(
  { length: frames },
  (_, f) =>
    (RUN_IN_CHANNEL_BITS +
      f * CHANNEL_BITS_PER_FRAME +
      FRAME_SYNC_CHANNEL_BITS +
      FRAME_DATA_CHANNEL_BITS / 2) *
    CHANNEL_BIT_LENGTH_MM,
);
const tau = 2 * Math.PI;

// Five groups identify themselves by count, independent of drive start angle.
// Keep the spacing angular so every individual stroke points at the hub.
export function isSpoke(angle: number, group: number, center = (group * tau) / trims.length) {
  const relative = angle - center;
  const delta = relative - tau * Math.round(relative / tau);
  const index = delta / spokeSpacing + group / 2;
  const nearest = Math.round(index);
  return nearest >= 0 && nearest <= group && Math.abs(index - nearest) * spokeSpacing < spokeHalfWidth;
}

export function driveTest(stock: BdStock, verifyShear?: number) {
  const base = bdGeometry(stock);
  const candidates = trims.map((trim, i) => ({
    geometry: bdGeometry(stock, trim),
    center: (i * tau) / trims.length,
  }));
  if (verifyShear !== undefined) {
    if (!Number.isInteger(verifyShear) || Math.abs(verifyShear) > 60)
      throw new Error("Use a whole number from −60 to +60 for --verify-shear.");
    // Six bars are a separate visual check, never a replacement for a
    // numbered group. Anchor them midway between groups 1 and 2 at 35 mm,
    // leaving clear gaps across the entire band even at the encoder limits.
    const geometry = bdGeometry(stock, verifyShear);
    const arc = base.arcLengthAtRadius(35);
    const drift = geometry.locateArc(arc).spiralAngleRad - base.locateArc(arc).spiralAngleRad;
    candidates.push({ geometry, center: tau / 10 - drift });
  }
  const writer = new FrameWriter();
  const pattern = writer.frames;
  const end = base.radiusAfterClusters(driveTestClusters);
  const guide = {
    stock,
    clusters: driveTestClusters,
    innerRadiusMm: base.r0,
    outerRadiusMm: end,
    ringWidthMm: 0.8,
    ringsFromHub: rings.map((n) => "0x" + n.toString(16).padStart(2, "0")),
    brightFramePercent: [25, 50, 75],
    spokeStartMm: base.r0 + 6.4,
    groups: trims.map((trim, i) => ({ bars: i + 1, shearDegrees: trim })),
    ...(verifyShear !== undefined && { verification: { bars: 6, shearDegrees: verifyShear, between: [1, 2] } }),
  };
  function generate(cluster: number, bytes = new Uint8Array(PAYLOAD_BYTES_PER_CLUSTER)) {
    if (!Number.isInteger(cluster) || cluster < 0 || cluster >= driveTestClusters)
      throw new RangeError("Invalid drive test cluster");
    if (cluster === 0) {
      const first = generateIsoClusters({
        mode: "calibration",
        format: "bdr",
        bdStock: stock,
        clusters: driveTestClusters,
        createdAt: new Date("2026-01-01T00:00:00Z"),
        volumeId: "HD_DRIVE_TEST",
      }).next();
      if (first.done) throw new Error("Missing volume descriptor");
      // The chooser reads the stock from the fixed-width ISO 9660 system identifier.
      const id = ((stock.includes(",") ? "HD_STK_" : "HD_STOCK_") + stock.toUpperCase()).padEnd(32, " ");
      first.value.bytes.set(Uint8Array.from(id.split(""), (c) => c.charCodeAt(0)), 16 * BYTES_PER_SECTOR + 8);
      if (verifyShear !== undefined) {
        // ISO 9660 PVD Application Use. Old readers still see all five original
        // controls. New readers bind the sixth choice to this exact test.
        const value = verifyShear + 60;
        first.value.bytes.set([0x48, 0x44, 0x36, 1, value, value ^ 0xff], 16 * BYTES_PER_SECTOR + 883);
      }
      bytes.set(first.value.bytes);
      return bytes;
    }
    const arc = cluster * CLUSTER_TRACK_LENGTH_MM;
    const startRadius = base.radiusAtArc(arc).radiusMm;
    if (startRadius < guide.spokeStartMm) {
      for (let f = 0; f < frames; f++) {
        const radius = Math.sqrt(startRadius ** 2 + 2 * base.b * offsets[f]);
        const band = Math.floor((radius - base.r0) / guide.ringWidthMm);
        if (band < rings.length) pattern[f] = rings[band];
        else if (band < 8) pattern[f] = (f + cluster) % 4 < band - 4 ? 0x44 : 0xaa;
        else {
          // Only the single cluster straddling the control/spoke boundary needs both.
          pattern[f] = candidates.some(({ geometry: g, center }, i) => {
            const r = g.radiusAtArc(arc).radiusMm;
            const turn = (2 * offsets[f]) / (r + Math.sqrt(r * r + 2 * g.b * offsets[f]));
            return isSpoke(-(r - g.r0) / g.b - turn, i, center);
          })
            ? 0x44
            : 0xaa;
        }
      }
    } else {
      pattern.fill(0xaa);
      // Solve each bar's two angular boundaries for arc offsets instead of
      // evaluating all five geometries at every frame midpoint. A cluster
      // covers less than half a turn, so only the closest revolution can hit.
      for (const [i, { geometry: g, center: bearing }] of candidates.entries()) {
        const r = g.radiusAtArc(arc).radiusMm;
        const theta = -(r - g.r0) / g.b;
        const boundary = (turn: number) => ((r + (g.b * turn) / 2) * turn - offsets[0]) / frameLength;
        for (let j = 0; j <= i; j++) {
          const delta = theta - (bearing + (j - i / 2) * spokeSpacing);
          const center = delta - tau * Math.round(delta / tau);
          const first = Math.max(0, Math.floor(boundary(center - spokeHalfWidth)) + 1);
          const last = Math.min(frames, Math.ceil(boundary(center + spokeHalfWidth)));
          if (last > first) pattern.fill(0x44, first, last);
        }
      }
    }
    writer.write(bytes, FIRST_LAYER0_PSN + cluster * SECTORS_PER_CLUSTER);
    return bytes;
  }
  return { guide, generate };
}

// A batch is small enough to stream through JavaScriptCore without building
// an 8 GiB ArrayBuffer. Every batch includes exactly 16 complete clusters.
export function makeDriveTest(stock: BdStock) {
  const { generate } = driveTest(stock);
  return (start: number) => {
    if (!Number.isInteger(start) || start < 0 || start % 16 || start >= driveTestClusters)
      throw new RangeError("Invalid test batch");
    const bytes = new Uint8Array(16 * PAYLOAD_BYTES_PER_CLUSTER);
    for (let i = 0; i < 16; i++) {
      generate(start + i, bytes.subarray(i * PAYLOAD_BYTES_PER_CLUSTER, (i + 1) * PAYLOAD_BYTES_PER_CLUSTER));
    }
    return bytes;
  };
}
