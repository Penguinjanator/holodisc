import { BYTES_PER_SECTOR, SECTORS_PER_CLUSTER } from "./params";

export const CD_INNER_RADIUS_MM = 25;
export const CD_OUTER_RADIUS_MM = 58;
export const CD_CLUSTERS = 359_840 / SECTORS_PER_CLUSTER;
export const CD_EFFECT_LABEL = "2D Reflective Etching";
export const CD_EFFECT_DESCRIPTION = "CDs have a nominal 1.6 µm track pitch. HoloDisc uses track reflectance for flat images and line art.";
export const CD_CALIBRATION_SPOKE = "CD-RW Calibration Spoke";

const FRAMES_PER_SECTOR = 98;
const LOOKAHEAD_FRAMES = 108;
const NOMINAL_TRACK_PITCH_UM = 1.6;
const RECORDER_PHASE_COUNT = 6;

export interface CdCalibration {
  trackPitchUm?: number;
  sectorTrackLengthMm?: number;
  /** ECMA-130 §16 sector start at frame byte 4n, where n is 0–5. */
  recorderPhase?: number;
}

// Annex B: x^15 + x + 1, fixed seed 1. The sync has no mask.
const mask = new Uint8Array(2340);
let state = 1;
for (let i = 0; i < mask.length; i++) {
  for (let bit = 0; bit < 8; bit++) {
    mask[i] |= (state & 1) << bit;
    state = (state >> 1) | (((state ^ (state >> 1)) & 1) << 14);
  }
}

// Annex C Fig. C.4. C2 parity occupies slots 12–15.
const wordOrder = [0, 4, 8, 1, 5, 9, 2, 6, 10, 3, 7, 11];
const delays = Array.from({ length: RECORDER_PHASE_COUNT }, (_, phase) =>
  Uint16Array.from({ length: BYTES_PER_SECTOR }, (_, byte) => {
    const frameByte = byte + 16 + 4 * phase;
    const f1 = (frameByte % 24) ^ 1;
    const pair = wordOrder.indexOf(f1 >> 1);
    const slot = 2 * pair + f1 % 2 + (pair >= 6 ? 4 : 0);
    return Math.floor(frameByte / 24) + (pair < 6 ? 2 : 0) + 4 * slot + (slot % 2 === 0 ? 1 : 0);
  }),
);

function phaseDelays(phase: number): Uint16Array {
  if (!Number.isInteger(phase) || phase < 0 || phase >= RECORDER_PHASE_COUNT) {
    throw new RangeError("CD recorder phase must be in 0..5");
  }
  return delays[phase];
}

export function createCdGeometry(calibration: CdCalibration = {}) {
  const b = (calibration.trackPitchUm ?? NOMINAL_TRACK_PITCH_UM) / 1000 / (2 * Math.PI);
  if (!Number.isFinite(b) || b <= 0) throw new RangeError("CD track pitch must be finite and positive");
  // Without a measured sector length, fit the data band at the calibrated pitch.
  const sectorLengthMm = calibration.sectorTrackLengthMm ??
    (CD_OUTER_RADIUS_MM ** 2 - CD_INNER_RADIUS_MM ** 2) / (2 * b * CD_CLUSTERS * SECTORS_PER_CLUSTER);
  if (!Number.isFinite(sectorLengthMm) || sectorLengthMm <= 0) {
    throw new RangeError("CD sector track length must be finite and positive");
  }
  const recorderPhase = calibration.recorderPhase ?? 0;
  phaseDelays(recorderPhase);
  const point = (arc: number) => {
    const radiusMm = Math.sqrt(CD_INNER_RADIUS_MM ** 2 + 2 * b * arc);
    return { radiusMm, thetaRad: -2 * arc / (radiusMm + CD_INNER_RADIUS_MM) };
  };
  return {
    sectorLengthMm,
    recorderPhase,
    locateSector: (lba: number) => point(lba * sectorLengthMm),
    locateFrame: (frame: number) => point((frame + 0.5) * (sectorLengthMm / FRAMES_PER_SECTOR)),
    radiusAfterClusters: (clusters: number) => point(clusters * SECTORS_PER_CLUSTER * sectorLengthMm).radiusMm,
  };
}

export const CD_GEOMETRY = createCdGeometry();

export function cdClustersToRadius(radiusMm: number): number {
  return Math.ceil(Math.max(0, radiusMm ** 2 - CD_INNER_RADIUS_MM ** 2)
    * CD_CLUSTERS / (CD_OUTER_RADIUS_MM ** 2 - CD_INNER_RADIUS_MM ** 2));
}

export function cdClusterTargets(lba: number, shearTrimDeg: number,
                                 sample: (r: number, theta: number) => number,
                                 geometry = CD_GEOMETRY): Uint8Array {
  const trim = Number.isFinite(shearTrimDeg) ? Math.min(60, Math.max(-60, shearTrimDeg)) : 0;
  const shear = Math.tan(trim * Math.PI / 180);
  return Uint8Array.from({ length: FRAMES_PER_SECTOR * SECTORS_PER_CLUSTER + LOOKAHEAD_FRAMES }, (_, i) => {
    const frame = lba * FRAMES_PER_SECTOR + i;
    const { radiusMm, thetaRad } = geometry.locateFrame(frame);
    const level = Math.round(255 * Math.min(1, Math.max(0, sample(radiusMm, thetaRad - (radiusMm - 40) / 40 * shear))));
    let hash = Math.imul(frame, 0x9E3779B9);
    hash = Math.imul(hash ^ (hash >>> 16), 0x85EBCA6B);
    hash ^= hash >>> 13;
    return level === 255 || (hash >>> 24) < level ? 0x47 : 0x39;
  });
}

export function writeCdPayload(target: Uint8Array, sectorInCluster: number, cluster: Uint8Array, recorderPhase = 0): void {
  const delay = phaseDelays(recorderPhase);
  const sourceFrame = sectorInCluster * FRAMES_PER_SECTOR;
  const destByte = sectorInCluster * BYTES_PER_SECTOR;
  for (let i = 0; i < BYTES_PER_SECTOR; i++) {
    cluster[destByte + i] = target[sourceFrame + delay[i]] ^ mask[i + 4];
  }
}

export function sampleCdCalibrationSpoke(radiusMm: number, thetaRad: number): number {
  if (radiusMm < 35 || radiusMm >= 45) return 0;
  const step = Math.PI / 6;
  const center = Math.round(thetaRad / step) * step;
  return Math.abs(thetaRad - center) * radiusMm < 0.3 ? 1 : 0;
}
