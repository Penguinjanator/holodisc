/** Experimental CMCMAG BA5 image writer. No device I/O or production encoder switches. */
import { invertSectorScramblerInto } from "../core/optical/channel";
import { generateIsoClusters } from "../core/optical/isoWriter";
import {
  BluRayTrackGeometry,
  BYTES_PER_SECTOR,
  CHANNEL_BITS_PER_FRAME,
  CHANNEL_BIT_LENGTH_MM,
  CLUSTERS_PER_LAYER,
  CLUSTER_TRACK_LENGTH_MM,
  DATA_FRAME_BYTES,
  FIRST_LAYER0_PSN,
  FRAME_SYNC_CHANNEL_BITS,
  PAYLOAD_BYTES_PER_CLUSTER,
  RUN_IN_CHANNEL_BITS,
  SECTORS_PER_CLUSTER,
} from "../core/optical/params";

export const calibrationClusters = 8192;
const inner = 23.986982,
  outer = 57.9879;
const tau = 2 * Math.PI;
const length = CLUSTERS_PER_LAYER * CLUSTER_TRACK_LENGTH_MM;

// Fit the same spindle endpoints as BluRaySpiralGeometry, not the nominal 24–58 mm band.
function fitSpiral() {
  let lo = 0.3,
    hi = 0.34;
  for (let n = 0; n < 48; n++) {
    const pitch = (lo + hi) / 2;
    const geo = new BluRayTrackGeometry({ innerRadiusMm: inner, trackPitchUm: pitch });
    if (geo.arcLengthAtRadius(outer) > length) lo = pitch;
    else hi = pitch;
  }
  return new BluRayTrackGeometry({ innerRadiusMm: inner, trackPitchUm: (lo + hi) / 2 });
}
export const ba5 = fitSpiral();

// ISO/IEC 30190 midpoint convention shared by native BluRayPayloadLayout.
// Interleaving places consecutive user bytes in different recording frames.
export function payloadBit(index: number) {
  const serial = Math.floor(index / BYTES_PER_SECTOR) * DATA_FRAME_BYTES + (index % BYTES_PER_SECTOR);
  const col = Math.floor(serial / 216),
    row = serial % 216;
  const frame = 2 * row + (col & 1);
  const ldc = ((col >> 1) + 152 - ((row * 3) % 152)) % 152;
  const midpoint = (ldc + Math.floor(ldc / 38)) * 8 + 4;
  const dc = midpoint < 25 ? 0 : 1 + Math.floor((midpoint - 25) / 45);
  return (
    RUN_IN_CHANNEL_BITS + frame * CHANNEL_BITS_PER_FRAME + FRAME_SYNC_CHANNEL_BITS + 1.5 * (midpoint + dc)
  );
}
const offsets = Float64Array.from(
  { length: PAYLOAD_BYTES_PER_CLUSTER },
  (_, i) => payloadBit(i) * CHANNEL_BIT_LENGTH_MM,
);

export const matrixAngles = [0, 15, -15, 30, -30, 45, -45, 60, 90] as const;
const sectors = matrixAngles.map((angle) => ({
  t: Math.cos((angle * Math.PI) / 180),
  r: Math.sin((angle * Math.PI) / 180),
}));
const swatches = [0x09, 0x9e, 0xaa, 0x44, 0x11];
const period = 64 * CHANNEL_BIT_LENGTH_MM * 1000;
const grating = (cycles: number) => (Math.abs(cycles - Math.round(cycles)) >= 0.25 ? 0x09 : 0x9e);
function noise(i: number) {
  i = Math.imul(i ^ (i >>> 16), 0x7feb352d);
  i = Math.imul(i ^ (i >>> 15), 0x846ca68b);
  return (i ^ (i >>> 16)) & 1 ? 0x09 : 0x9e;
}

// theta is the clockwise track coordinate in a positive-CCW data-side frame.
export function calibrationTarget(r: number, theta: number, byteId: number) {
  if (r < 24.05 || r >= 25.2) return 0xaa;
  const turns = theta / tau;
  const deg = (turns - Math.floor(turns)) * 360;
  const k = Math.floor((deg + 10) / 40) % 9;
  const sector = sectors[k];
  let delta = deg - (10 + 40 * k);
  if (delta > 180) delta -= 360;
  // 4° gaps and an asymmetric index mark at the first sector boundary.
  if (Math.abs(delta) >= 18) return k === 0 && delta < 0 ? 0x9e : 0xaa;
  const u = r * 1000 * ((delta * Math.PI) / 180);
  if (r < 24.3) {
    if (k < 5) return swatches[k];
    if (k === 8) return noise(byteId);
    return grating(u / ((k === 5 ? 48 : k === 6 ? 64 : 96) * CHANNEL_BIT_LENGTH_MM * 1000));
  }
  if (r < 24.65) {
    // All 41 shear values across the nine sectors. A central 0.35 mm
    // stripe checks registration over more than a thousand track turns.
    const slot = Math.min(40, Math.floor(((k + (delta + 18) / 36) * 41) / 9));
    const slip = (slot - 20) * 0.01;
    const localAngle = (delta * Math.PI) / 180;
    const v = (r - 24.475) / ba5.pitchMm;
    return grating((24475 * localAngle + slip * v) / period);
  }
  if (r >= 25.05) return noise(byteId);
  // Fixed Cartesian grating in each sector. Include track curvature.
  const a = (delta * Math.PI) / 180;
  const tangent = 1000 * r * Math.sin(a),
    radial = 1000 * (r * Math.cos(a) - 24.85);
  return grating((tangent * sector.t + radial * sector.r) / period);
}

// Integrate a constant arc displacement per revolution over the changing radius.
export function registrationAngle(radiusMm: number, slipUm: number, geometry = ba5) {
  return slipUm === 0 ? 0 : (slipUm * Math.log(radiusMm / inner)) / (1000 * geometry.pitchMm);
}

export type DiscTarget = ((xMm: number, yMm: number) => number) & { readonly sourceX?: 0 | 60 };
export function experimentalCluster(cluster: number, atlas?: DiscTarget, slipUm = 0, geometry = ba5) {
  const total = atlas ? CLUSTERS_PER_LAYER : calibrationClusters;
  if (!Number.isInteger(cluster) || cluster < 0 || cluster >= total)
    throw new RangeError("Invalid BD-R cluster");
  if (!Number.isFinite(slipUm) || Math.abs(slipUm) > 0.2 || (!atlas && slipUm !== 0))
    throw new RangeError("Invalid registration trim");
  if (cluster === 0) {
    const first = generateIsoClusters({
      mode: "calibration",
      format: "bdr",
      clusters: total,
      createdAt: new Date("2026-01-01T00:00:00Z"),
      // Bind the lighting instructions to the actual atlas, independent of the filename.
      volumeId: !atlas ? "HD_FP_CAL" : atlas.sourceX === 0 ? "HD_FP_RADIAL" : "HD_FP_EXPERIMENT",
    }).next();
    if (first.done) throw new Error("Missing ISO metadata");
    // A project title can normalize to HD_FP_RADIAL. Require a second, non-title
    // marker in the ISO system identifier, just as the drive-test chooser does.
    if (atlas?.sourceX === 0) {
      const id = "HD_BA5_532NM_R0_Z530".padEnd(32, " ");
      first.value.bytes.set(new TextEncoder().encode(id), 16 * BYTES_PER_SECTOR + 8);
    }
    return first.value.bytes;
  }
  const bytes = new Uint8Array(PAYLOAD_BYTES_PER_CLUSTER);
  const target = new Uint8Array(BYTES_PER_SECTOR);
  const startArc = cluster * CLUSTER_TRACK_LENGTH_MM;
  const { radiusMm: r0 } = geometry.radiusAtArc(startArc);
  const baseTheta = -(r0 - inner) / geometry.b;
  const psn = FIRST_LAYER0_PSN + cluster * SECTORS_PER_CLUSTER;
  for (let s = 0; s < SECTORS_PER_CLUSTER; s++) {
    const start = s * BYTES_PER_SECTOR;
    for (let i = 0; i < BYTES_PER_SECTOR; i++) {
      const ds = offsets[start + i];
      // Invert the small local arc analytically. Rationalization avoids
      // subtracting nearly equal radii. The omitted b²/r² term is < 5e-12.
      const turn = (2 * ds) / (r0 + Math.sqrt(r0 * r0 + 2 * geometry.b * ds));
      const r = r0 + turn * geometry.b;
      const theta = baseTheta - turn;
      if (atlas) {
        const a = theta + registrationAngle(r, slipUm, geometry);
        target[i] = atlas(r * Math.cos(a), r * Math.sin(a));
      } else {
        target[i] = calibrationTarget(r, theta, cluster * PAYLOAD_BYTES_PER_CLUSTER + start + i);
      }
    }
    invertSectorScramblerInto(target, psn + s, bytes, start);
  }
  return bytes;
}
