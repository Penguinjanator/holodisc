import { diffractOrder } from "./optics";
import { TRACK_PITCH_UM } from "./params";
import { carriers } from "./carrierTable";

export interface CarrierProfile {
  id: string;
  label: string;
  bytes: number[];
  /** Dominant tangential period (mark + space) in µm. */
  periodUm: number;
  dominantRun: number;
  /** Share of runs equal to the dominant run (grating purity). */
  purity: number;
  transitionDensity: number;
  /** Fraction of first-order spectral energy escaping into air. */
  escapingFraction: number;
  tirFraction: number;
  /** First-order colour at Δu = 0.6. */
  hex: string;
  preset: boolean;
}

const presets = carriers.filter(profile => profile.preset);

export function presetCarrierProfiles(): CarrierProfile[] {
  return presets;
}

/** Presets plus every repeated single byte whose 17PP stream is a clean grating. */
export function carrierLibrary(): CarrierProfile[] {
  return carriers;
}

/** The carrier with the least escaping first-order energy (TIR black). */
export function darkFieldCarrier(): CarrierProfile {
  return presetCarrierProfiles().reduce((a, b) => (b.escapingFraction < a.escapingFraction ? b : a));
}

/** The longest clean period: brightest, widest escaping +1 order. */
export function brightCarrier(): CarrierProfile {
  return carrierLibrary().reduce((a, b) => (b.periodUm * b.purity > a.periodUm * a.purity ? b : a));
}

export interface GratingCellRequest {
  /** Desired tangential period Λt (µm). */
  targetPeriodUm: number;
  /** 0 = black, 1 = full carrier duty. */
  brilliance: number;
  /** Force the TIR dark field regardless of brilliance. */
  dark?: boolean;
}

export interface GratingCell {
  carrier: CarrierProfile;
  filler: CarrierProfile;
  /** Fraction of bytes taken from the carrier (rest is dark filler). */
  duty: number;
  periodErrorUm: number;
  /** +1 order polar angle (deg) at 550 nm, normal incidence, or null if trapped. */
  plusOneAngleDeg: number | null;
}

export function solveGratingCell(request: GratingCellRequest): GratingCell {
  const filler = darkFieldCarrier();
  if (request.dark || request.brilliance <= 0) {
    return { carrier: filler, filler, duty: 0, periodErrorUm: 0, plusOneAngleDeg: null };
  }
  let best = carrierLibrary()[0];
  let bestScore = Infinity;
  for (const c of carrierLibrary()) {
    const score = Math.abs(c.periodUm - request.targetPeriodUm) / request.targetPeriodUm + (1 - c.purity) * 0.5 - (c.preset ? 0.02 : 0);
    if (score < bestScore) {
      bestScore = score;
      best = c;
    }
  }
  const order = diffractOrder([0, 0], 0.55, TRACK_PITCH_UM, best.periodUm, 0, 0, 1);
  return {
    carrier: best,
    filler,
    duty: Math.min(1, Math.max(0, request.brilliance)),
    periodErrorUm: best.periodUm - request.targetPeriodUm,
    plusOneAngleDeg: order.polarDeg,
  };
}

/**
 * Write `bytesPerCell` Q bytes per cell. Carrier and filler alternate in whole
 * pattern repeats (error-diffused by duty) so neither carrier is broken mid-run.
 */
export function generateCarrierStream(cells: GratingCell[], bytesPerCell: number): Uint8Array {
  const out = new Uint8Array(cells.length * bytesPerCell);
  let o = 0;
  for (const cell of cells) {
    let error = 0;
    let written = 0;
    while (written < bytesPerCell) {
      error += cell.duty;
      const useCarrier = error >= 0.5;
      if (useCarrier) error -= 1;
      const bytes = useCarrier ? cell.carrier.bytes : cell.filler.bytes;
      const reps = Math.max(1, Math.round(8 / bytes.length));
      for (let r = 0; r < reps; r++) {
        for (const b of bytes) {
          if (written >= bytesPerCell) break;
          out[o++] = b;
          written++;
        }
      }
    }
  }
  return out;
}

/* --------------------------------------------- Phase 2 (specification) -- */

/**
 * Phase-2 full-stack planner. A BD-R cluster is 496 recording frames; the
 * 64 KiB payload + EDC is spread by the RS(248, 216) long-distance code
 * (LDC, 304 codewords → 75 392 bytes) and interleaved with the 1 488-byte
 * burst-indicator subcode (BIS, RS(62, 30)). Every frame carries 1240 bits
 * plus 28 DC-control bits that the drive chooses, so only the frames whose
 * channel bits are reachable through the trellis can be designed.
 *
 * The planner searches the inverse problem: choose 216 information bytes per
 * LDC codeword so the 32 parity bytes, the BIS bytes and the drive's DC bits
 * still land on the desired run-length grating. In practice 431 of the 496
 * frames can be designed; the remaining frames hold BIS/parity-dominated
 * columns and are treated as noise in the hologram budget.
 */
export interface Tier2LdcBisPlanner {
  readonly framesPerCluster: 496;
  readonly designedFrames: 431;
  readonly ldcCode: { n: 248; k: 216 };
  /** Channel bits per BIS column the trellis must traverse. */
  readonly bisChannelBitsPerColumn: 69;
  /** Desired channel waveform for one cluster (962 136 bits incl. run-in/out). */
  planCluster(targetChannelBits: Uint8Array, psn: number): Tier2ClusterPlan;
}

export interface Tier2ClusterPlan {
  psn: number;
  /** 65 536-byte user payload to hand to the burner. */
  payload: Uint8Array;
  /** Per-frame Hamming distance between target and predicted channel bits. */
  frameErrors: Uint16Array;
  designedFrameMask: Uint8Array;
}
