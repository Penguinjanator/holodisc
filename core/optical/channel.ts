/**
 * BD channel layer: EDC, data-frame scrambler (and its inverse), verified Q
 * byte carriers and the rate-2:3 17PP (1,7) run-length-limited modulator with
 * DC control and NRZI waveform synthesis.
 */
import {
  BYTES_PER_SECTOR,
  CHANNEL_BIT_LENGTH_NM,
  DATA_FRAME_BYTES,
  DC_BLOCK_BITS,
  DC_CONTROL_BITS_PER_FRAME,
  DC_FIRST_BLOCK_BITS,
  SECTORS_PER_CLUSTER,
} from "./params";

/* ------------------------------------------------------------------ EDC -- */

const EDC_POLY = 0x80000011;
const EDC_TABLE = (() => {
  const table = new Uint32Array(256);
  for (let i = 0; i < 256; i++) {
    let crc = i << 24;
    for (let bit = 0; bit < 8; bit++) {
      crc = crc & 0x80000000 ? ((crc << 1) ^ EDC_POLY) >>> 0 : (crc << 1) >>> 0;
    }
    table[i] = crc >>> 0;
  }
  return table;
})();

/** CRC-32 (poly 0x80000011, MSB-first, init 0, xorout 0) as 4 big-endian bytes. */
export function computeBluRayEdc(sector2048: Uint8Array): Uint8Array {
  let crc = 0;
  for (let i = 0; i < sector2048.length; i++) {
    crc = ((crc << 8) ^ EDC_TABLE[((crc >>> 24) ^ sector2048[i]) & 0xff]) >>> 0;
  }
  return new Uint8Array([(crc >>> 24) & 0xff, (crc >>> 16) & 0xff, (crc >>> 8) & 0xff, crc & 0xff]);
}

/** Bit-serial reference implementation (used by tests to verify the table). */
export function computeBluRayEdcBitwise(data: Uint8Array): number {
  let crc = 0;
  for (const byte of data) {
    for (let bit = 7; bit >= 0; bit--) {
      const inBit = (byte >> bit) & 1;
      const top = (crc >>> 31) & 1;
      crc = (crc << 1) >>> 0;
      if (top ^ inBit) crc = (crc ^ EDC_POLY) >>> 0;
    }
  }
  return crc >>> 0;
}

/* ------------------------------------------------------------ Scrambler -- */

/** One LFSR shift: x^16 + x^15 + x^13 + x^4 feedback taps (bits 15, 14, 12, 3). */
export function scramblerStep(state: number): number {
  const feedback = ((state >> 15) ^ (state >> 14) ^ (state >> 12) ^ (state >> 3)) & 1;
  return ((state << 1) | feedback) & 0xffff;
}

export function scramblerSeed(psn: number): number {
  return 0x8000 | ((psn >> 5) & 0x7fff);
}

// The LFSR is linear over GF(2), so 8 shifts are T_hi[s>>8] ^ T_lo[s&255].
const STEP8_HI = new Uint16Array(256);
const STEP8_LO = new Uint16Array(256);
for (let i = 0; i < 256; i++) {
  let hi = i << 8;
  let lo = i;
  for (let k = 0; k < 8; k++) {
    hi = scramblerStep(hi);
    lo = scramblerStep(lo);
  }
  STEP8_HI[i] = hi;
  STEP8_LO[i] = lo;
}

const CLUSTER_KEY_BYTES = DATA_FRAME_BYTES * SECTORS_PER_CLUSTER;
// Every sector in a cluster has the same seed. A sequential writer moves
// to the next seed once and never revisits the preceding 4096 entries.
const sectorKey = new Uint8Array(DATA_FRAME_BYTES);
let lastSeed = -1;

function cachedSectorKey(psn: number): Uint8Array {
  const seed = scramblerSeed(psn);
  if (lastSeed === seed) return sectorKey;
  const key = sectorKey;
  let state = seed;
  for (let i = 0; i < DATA_FRAME_BYTES; i++) {
    key[i] = state & 0xff;
    state = STEP8_HI[state >> 8] ^ STEP8_LO[state & 0xff];
  }
  lastSeed = seed;
  return key;
}

/** Copy the payload mask into caller-owned scratch space without exposing shared state. */
export function copySectorMask(psn: number, out: Uint8Array) {
  if (out.length !== DATA_FRAME_BYTES) throw new RangeError("Invalid BD mask length");
  out.set(cachedSectorKey(psn));
}

/**
 * ISO/IEC 30190 §13.4 data-frame scrambler mask. The register is seeded from
 * PSN >> 5 and restarted at byte 0 for every data frame, so all 32 sectors of
 * a cluster share one 2052-byte mask. Each key byte is the low byte of the
 * register, followed by eight shifts.
 */
export function sectorKeystream(psn: number, byteCount = DATA_FRAME_BYTES): Uint8Array {
  const n = Math.max(0, byteCount);
  if (n <= DATA_FRAME_BYTES) return cachedSectorKey(psn).slice(0, n);
  const key = new Uint8Array(n);
  let state = scramblerSeed(psn);
  for (let i = 0; i < n; i++) {
    key[i] = state & 0xff;
    state = STEP8_HI[state >> 8] ^ STEP8_LO[state & 0xff];
  }
  return key;
}

/**
 * Keystream for a whole cluster: the §13.4 byte-0 mask repeated for each of
 * the 32 data frames (2052 bytes apart).
 */
export function clusterKeystream(psn: number): Uint8Array {
  const sec = cachedSectorKey(psn);
  const out = new Uint8Array(CLUSTER_KEY_BYTES);
  for (let s = 0; s < SECTORS_PER_CLUSTER; s++) out.set(sec, s * DATA_FRAME_BYTES);
  return out;
}

/** Bit-serial reference keystream (slow; used to verify the table path). */
export function scramblerKeystreamBitwise(psn: number, byteCount: number): Uint8Array {
  let state = scramblerSeed(psn);
  const out = new Uint8Array(byteCount);
  for (let i = 0; i < byteCount; i++) {
    out[i] = state & 0xff;
    for (let k = 0; k < 8; k++) state = scramblerStep(state);
  }
  return out;
}

/**
 * Keystream bytes for the data frame at `psn` (starting at its first byte;
 * §13.4 resets the register for every frame).
 */
export function scramblerKeystream(psn: number, byteCount: number): Uint8Array {
  if (byteCount <= DATA_FRAME_BYTES) return sectorKeystream(psn, byteCount);
  return scramblerKeystreamBitwise(psn, byteCount);
}

/** XOR a 2052-byte data frame (2048 user + 4 EDC) with the PSN keystream. */
export function applyScrambler(dataFrame2052: Uint8Array, psn: number): Uint8Array {
  const key = scramblerKeystream(psn, dataFrame2052.length);
  const out = new Uint8Array(dataFrame2052.length);
  for (let i = 0; i < out.length; i++) out[i] = dataFrame2052[i] ^ key[i];
  return out;
}

/** Build the 2052-byte data frame (payload + EDC) the burner scrambles. */
export function buildDataFrame(payload2048: Uint8Array): Uint8Array {
  const frame = new Uint8Array(DATA_FRAME_BYTES);
  frame.set(payload2048.subarray(0, BYTES_PER_SECTOR));
  frame.set(computeBluRayEdc(frame.subarray(0, BYTES_PER_SECTOR)), BYTES_PER_SECTOR);
  return frame;
}

/**
 * Pre-invert the burner's hardware scrambler: returns the 2048-byte user
 * payload which, after EDC append and scrambling at `psn`, reproduces
 * `targetScrambled2048` verbatim on disc.
 */
export function invertSectorScrambler(targetScrambled2048: Uint8Array, psn: number): Uint8Array {
  if (targetScrambled2048.length !== BYTES_PER_SECTOR) {
    throw new RangeError(`expected ${BYTES_PER_SECTOR} bytes, got ${targetScrambled2048.length}`);
  }
  const key = cachedSectorKey(psn);
  const payload = new Uint8Array(BYTES_PER_SECTOR);
  for (let i = 0; i < BYTES_PER_SECTOR; i++) payload[i] = targetScrambled2048[i] ^ key[i];
  return payload;
}

/** In-place variant for streaming writers: XORs `target` into `out` at `outOffset`. */
export function invertSectorScramblerInto(
  target: Uint8Array,
  psn: number,
  out: Uint8Array,
  outOffset: number,
): void {
  const key = cachedSectorKey(psn);
  for (let i = 0; i < BYTES_PER_SECTOR; i++) out[outOffset + i] = target[i] ^ key[i];
}

export interface ScramblerVerification {
  ok: boolean;
  edc: Uint8Array;
  scrambled: Uint8Array;
}

/** Simulate the burner: EDC + scramble the payload and compare to the target. */
export function verifyInvertedSector(
  payload2048: Uint8Array,
  targetScrambled2048: Uint8Array,
  psn: number,
): ScramblerVerification {
  const frame = buildDataFrame(payload2048);
  const scrambled = applyScrambler(frame, psn);
  let ok = true;
  for (let i = 0; i < BYTES_PER_SECTOR; i++) {
    if (scrambled[i] !== targetScrambled2048[i]) {
      ok = false;
      break;
    }
  }
  const edc = frame.subarray(BYTES_PER_SECTOR);
  // The EDC protects the unscrambled payload; descrambling must restore it.
  const descrambled = applyScrambler(scrambled, psn);
  const check = computeBluRayEdc(descrambled.subarray(0, BYTES_PER_SECTOR));
  for (let i = 0; i < 4; i++) if (check[i] !== descrambled[BYTES_PER_SECTOR + i]) ok = false;
  return { ok, edc: edc.slice(), scrambled };
}

/* ------------------------------------------------------- Byte patterns -- */

export interface BytePattern {
  id: string;
  label: string;
  bytes: number[];
  referenceDominantRun: RunLength;
  /** Cluster-level density measured on burned discs (DiscImageStudio). */
  referenceDensity: number;
  referenceMetric: "3T cluster density" | "6T cluster density" | "transition density";
  role: string;
}

export type RunLength = 2 | 3 | 4 | 5 | 6 | 7 | 8;

/** Verified Q byte carriers from DiscImageStudio burn sweeps. */
export const PRESET_BYTE_PATTERNS: readonly BytePattern[] = [
  {
    id: "aa",
    label: "0xAA",
    bytes: [0xaa],
    referenceDominantRun: 3,
    referenceDensity: 0.854,
    referenceMetric: "3T cluster density",
    role: "Max 3T — densest short-period carrier; TIR dark field",
  },
  {
    id: "44",
    label: "0x44",
    bytes: [0x44],
    referenceDominantRun: 6,
    referenceDensity: 0.627,
    referenceMetric: "6T cluster density",
    role: "Max 6T — mid-period carrier",
  },
  {
    id: "11",
    label: "0x11",
    bytes: [0x11],
    referenceDominantRun: 6,
    referenceDensity: 1 / 6,
    referenceMetric: "transition density",
    role: "All 6T — clean single-period grating",
  },
  {
    id: "09",
    label: "0x09",
    bytes: [0x09],
    referenceDominantRun: 6,
    referenceDensity: 0.192,
    referenceMetric: "transition density",
    role: "Lowest repeated byte density",
  },
  {
    id: "9e",
    label: "0x9E",
    bytes: [0x9e],
    referenceDominantRun: 2,
    referenceDensity: 0.3861,
    referenceMetric: "transition density",
    role: "Highest repeated byte density",
  },
  {
    id: "0b72",
    label: "0x0B 0x72",
    bytes: [0x0b, 0x72],
    referenceDominantRun: 8,
    referenceDensity: 0.125,
    referenceMetric: "transition density",
    role: "Pure 8T — longest escaping period, brightest +1 order",
  },
  {
    id: "779de779de",
    label: "77 9D E7 79 DE",
    bytes: [0x77, 0x9d, 0xe7, 0x79, 0xde],
    referenceDominantRun: 2,
    referenceDensity: 0.4667,
    referenceMetric: "transition density",
    role: "6×2T + 1×3T — near-Nyquist mixed carrier",
  },
] as const;

export function parseHexBytes(text: string): number[] {
  const cleaned = text.trim().replace(/0x/gi, "").replace(/[^0-9a-f]/gi, "");
  if (!cleaned.length || cleaned.length % 2) throw new Error(`invalid hex byte string: "${text}"`);
  const out: number[] = [];
  for (let i = 0; i < cleaned.length; i += 2) out.push(parseInt(cleaned.slice(i, i + 2), 16));
  return out;
}

export function bytesToBits(bytes: ArrayLike<number>): Uint8Array {
  const bits = new Uint8Array(bytes.length * 8);
  for (let i = 0; i < bytes.length; i++) {
    for (let b = 0; b < 8; b++) bits[i * 8 + b] = (bytes[i] >> (7 - b)) & 1;
  }
  return bits;
}

export function repeatBytes(pattern: ArrayLike<number>, count: number): Uint8Array {
  const out = new Uint8Array(count);
  for (let i = 0; i < count; i++) out[i] = pattern[i % pattern.length];
  return out;
}

/* ------------------------------------------------------------- 1-7PP ---- */

/** ISO/IEC 30190 17PP conversion table (data word → channel word). */
export const PP17_TABLE: Readonly<Record<string, string>> = {
  "11": "*0*",
  "10": "001",
  "01": "010",
  "0011": "010100",
  "0010": "010000",
  "0001": "000100",
  "000011": "000100100",
  "000010": "000100000",
  "000001": "010100100",
  "000000": "010100000",
  "00001000": "000100100100",
  "00000000": "010100100100",
};
/** RMTR substitution applied when the preceding channel word is 010. */
export const PP17_RMTR_DATA = "110111";
export const PP17_RMTR_CODE = "001000000";
/** Termination words for a stream ending inside a 0-prefixed word. */
export const PP17_TERMINATION: Readonly<Record<string, string>> = { "00": "010", "0000": "010100" };

function bitsToString(bits: ArrayLike<number>, start: number, len: number): string {
  let s = "";
  for (let i = start; i < start + len && i < bits.length; i++) s += bits[i] ? "1" : "0";
  return s;
}

function leadingZeros(code: string): number {
  const i = code.indexOf("1");
  return i < 0 ? code.length : i;
}

interface ParsedWord {
  data: string;
  code: string;
  termination?: boolean;
}

/** Parse one data word at `i` (longest-prefix rules of the 17PP table). */
function parseWord(bits: ArrayLike<number>, i: number, lastBit: number): ParsedWord {
  const remain = bits.length - i;
  const w8 = remain >= 8 ? bitsToString(bits, i, 8) : "";
  if (w8 === "00001000" || w8 === "00000000") return { data: w8, code: PP17_TABLE[w8] };
  const w2 = bitsToString(bits, i, 2);
  if (remain >= 2 && w2 !== "00") {
    if (w2 === "11") return { data: w2, code: lastBit ? "000" : "101" };
    return { data: w2, code: PP17_TABLE[w2] };
  }
  const w4 = bitsToString(bits, i, 4);
  if (remain >= 4 && w4 !== "0000") return { data: w4, code: PP17_TABLE[w4] };
  const w6 = bitsToString(bits, i, 6);
  if (remain >= 6) return { data: w6, code: PP17_TABLE[w6] };
  // Termination: stream ends inside a 0-prefixed word.
  if (remain >= 4) return { data: "0000", code: PP17_TERMINATION["0000"], termination: true };
  return { data: "00", code: PP17_TERMINATION["00"], termination: true };
}

export interface ModulationResult {
  channelBits: Uint8Array;
  rmtrSubstitutions: number;
  terminated: boolean;
}

/**
 * Rate-2:3 17PP modulation. An odd trailing bit is padded with 0. The RMTR
 * substitution (110111 → 001000000 after 010) is applied only when the
 * following word keeps the k = 7 limit (lookahead guard).
 */
export function modulate17PPDetailed(bits: Uint8Array | number[], initialLastBit = 0): ModulationResult {
  const src = bits.length % 2 ? [...Array.from(bits), 0] : bits;
  const out: number[] = [];
  let lastBit = initialLastBit & 1;
  let prevCode = "";
  let i = 0;
  let rmtr = 0;
  let terminated = false;
  while (i < src.length) {
    if (prevCode.endsWith("010") && src.length - i >= 6 && bitsToString(src, i, 6) === PP17_RMTR_DATA) {
      const next = i + 6 < src.length ? parseWord(src, i + 6, 0) : null;
      if (!next || leadingZeros(next.code) <= 1) {
        for (const c of PP17_RMTR_CODE) out.push(c === "1" ? 1 : 0);
        prevCode = PP17_RMTR_CODE;
        lastBit = 0;
        i += 6;
        rmtr++;
        continue;
      }
    }
    const word = parseWord(src, i, lastBit);
    if (word.termination) terminated = true;
    for (const c of word.code) out.push(c === "1" ? 1 : 0);
    lastBit = word.code.endsWith("1") ? 1 : 0;
    prevCode = word.code;
    i += word.data.length;
  }
  return { channelBits: Uint8Array.from(out), rmtrSubstitutions: rmtr, terminated };
}

export function modulate17PP(bits: Uint8Array | number[]): Uint8Array {
  return modulate17PPDetailed(bits).channelBits;
}

/** Running digital sum of the NRZI waveform (+1 land / −1 pit) after modulation. */
export function nrziDigitalSum(channelBits: ArrayLike<number>, startLevel = 0): { dsv: number; level: number } {
  let level = startLevel;
  let dsv = 0;
  for (let i = 0; i < channelBits.length; i++) {
    if (channelBits[i]) level ^= 1;
    dsv += level ? 1 : -1;
  }
  return { dsv, level };
}

/**
 * Insert the 28 DC-control bits of a recording frame (after the first 25 data
 * bits and after each following 45-bit block), choosing each bit to minimise
 * the |running digital sum| of the modulated stream. Accepts any number of
 * 1240-bit frames; a partial trailing frame is handled the same way.
 */
export function insertDcControl(payloadBits: Uint8Array | number[]): {
  dataBits: Uint8Array;
  dcBits: number[];
} {
  const blocks: number[][] = [];
  let i = 0;
  let inFrame = 0;
  while (i < payloadBits.length) {
    const size = inFrame === 0 ? DC_FIRST_BLOCK_BITS : DC_BLOCK_BITS;
    blocks.push(Array.from(payloadBits.slice(i, i + size)));
    i += size;
    inFrame = (inFrame + 1) % DC_CONTROL_BITS_PER_FRAME;
  }
  const chosen: number[] = [];
  const dcBits: number[] = [];
  for (let b = 0; b < blocks.length; b++) {
    chosen.push(...blocks[b]);
    const lookahead = blocks[b + 1] ?? [];
    let best = 0;
    let bestScore = Infinity;
    for (const candidate of [0, 1]) {
      const trial = modulate17PP([...chosen, candidate, ...lookahead]);
      const score = Math.abs(nrziDigitalSum(trial).dsv);
      if (score < bestScore) {
        bestScore = score;
        best = candidate;
      }
    }
    chosen.push(best);
    dcBits.push(best);
  }
  return { dataBits: Uint8Array.from(chosen), dcBits };
}

export interface RunLengthHistogram {
  /** Counts indexed by run length in T (index 0/1 unused; 9 collects ≥ 9T). */
  counts: number[];
  total: number;
}

export interface ChannelWaveform {
  channelBits: Uint8Array;
  /** NRZI level per channel bit (1 = pit/mark, 0 = land/space). */
  levels: Uint8Array;
  /** Channel-bit indices where the NRZI level toggles. */
  transitions: number[];
  runLengths: number[];
  histogram: RunLengthHistogram;
  transitionDensity: number;
  dominantRun: number;
  meanRunT: number;
  /** Dominant tangential period (mark + space) in µm. */
  dominantPeriodUm: number;
  dsv: number;
  minRun: number;
  maxRun: number;
  rllOk: boolean;
}

/** NRZI differential synthesis: a channel 1 toggles the write level. */
export function synthesizeWaveform(channelBits: Uint8Array, startLevel = 0): ChannelWaveform {
  const levels = new Uint8Array(channelBits.length);
  const transitions: number[] = [];
  let level = startLevel;
  let ones = 0;
  for (let i = 0; i < channelBits.length; i++) {
    if (channelBits[i]) {
      level ^= 1;
      transitions.push(i);
      ones++;
    }
    levels[i] = level;
  }
  const runLengths: number[] = [];
  for (let t = 1; t < transitions.length; t++) runLengths.push(transitions[t] - transitions[t - 1]);
  const counts = new Array<number>(10).fill(0);
  for (const run of runLengths) counts[Math.min(run, 9)]++;
  let dominantRun = 0;
  for (let t = 2; t <= 9; t++) if (counts[t] > (counts[dominantRun] ?? 0)) dominantRun = t;
  const meanRunT = runLengths.length ? runLengths.reduce((a, b) => a + b, 0) / runLengths.length : 0;
  const minRun = runLengths.length ? Math.min(...runLengths) : 0;
  const maxRun = runLengths.length ? Math.max(...runLengths) : 0;
  return {
    channelBits,
    levels,
    transitions,
    runLengths,
    histogram: { counts, total: runLengths.length },
    transitionDensity: channelBits.length ? ones / channelBits.length : 0,
    dominantRun,
    meanRunT,
    dominantPeriodUm: (2 * dominantRun * CHANNEL_BIT_LENGTH_NM) / 1000,
    dsv: nrziDigitalSum(channelBits, startLevel).dsv,
    minRun,
    maxRun,
    rllOk: runLengths.every((r) => r >= 2 && r <= 8),
  };
}

/** Strict RLL(1,7) check including the leading and trailing partial runs. */
export function checkRll17(channelBits: ArrayLike<number>): { ok: boolean; minRun: number; maxZeros: number } {
  let minRun = Infinity;
  let maxZeros = 0;
  let zeros = 0;
  let seenOne = false;
  for (let i = 0; i < channelBits.length; i++) {
    if (channelBits[i]) {
      if (seenOne) minRun = Math.min(minRun, zeros + 1);
      seenOne = true;
      zeros = 0;
    } else {
      zeros++;
      maxZeros = Math.max(maxZeros, zeros);
    }
  }
  return { ok: minRun >= 2 && maxZeros <= 7, minRun: Number.isFinite(minRun) ? minRun : 0, maxZeros };
}

export interface PatternAnalysis {
  bytes: number[];
  waveform: ChannelWaveform;
  dcBits: number[];
  rmtrSubstitutions: number;
}

/**
 * Model one or more recording frames of a repeated Q carrier: 1240 payload
 * bits per frame, DC-control insertion, 17PP modulation and NRZI synthesis.
 */
export function analyzeBytePattern(bytes: ArrayLike<number>, options: { frames?: number; dcControl?: boolean } = {}): PatternAnalysis {
  const frames = options.frames ?? 2;
  const payloadBytes = Math.ceil((frames * 1240) / 8);
  const bits = bytesToBits(repeatBytes(bytes, payloadBytes)).subarray(0, frames * 1240);
  const { dataBits, dcBits } = options.dcControl === false ? { dataBits: bits, dcBits: [] } : insertDcControl(bits);
  const modulation = modulate17PPDetailed(dataBits);
  return {
    bytes: Array.from(bytes),
    waveform: synthesizeWaveform(modulation.channelBits),
    dcBits,
    rmtrSubstitutions: modulation.rmtrSubstitutions,
  };
}

/**
 * 17PP decoder (inverse table with backtracking) used to verify round trips.
 * Several channel words share prefixes (e.g. 000100·000100 vs 000100000·100),
 * so the parse is resolved by requiring the remainder to decode as well.
 */
export function demodulate17PP(channelBits: ArrayLike<number>, dataLength: number): Uint8Array {
  const inverse = new Map<string, string>();
  for (const [data, code] of Object.entries(PP17_TABLE)) if (code !== "*0*") inverse.set(code, data);
  const n = channelBits.length - (channelBits.length % 3);
  const failed = new Set<string>();
  const solve = (i: number, lastBit: number, prev010: boolean): string[] | null => {
    if (i >= n) return [];
    const key = `${i}|${lastBit}|${prev010 ? 1 : 0}`;
    if (failed.has(key)) return null;
    const candidates: Array<[string, string]> = [];
    if (prev010) candidates.push([PP17_RMTR_CODE, PP17_RMTR_DATA]);
    for (const len of [12, 9, 6, 3]) {
      const code = bitsToString(channelBits, i, len);
      if (code.length !== len) continue;
      if (len === 3 && code === (lastBit ? "000" : "101")) candidates.push([code, "11"]);
      const data = inverse.get(code);
      if (data) candidates.push([code, data]);
      if (i + len >= n && PP17_TERMINATION["0000"] === code) candidates.push([code, "0000"]);
      if (i + len >= n && PP17_TERMINATION["00"] === code) candidates.push([code, "00"]);
    }
    for (const [code, data] of candidates) {
      if (bitsToString(channelBits, i, code.length) !== code) continue;
      const rest = solve(i + code.length, code.endsWith("1") ? 1 : 0, code === "010");
      if (rest) return [data, ...rest];
    }
    failed.add(key);
    return null;
  };
  const words = solve(0, 0, false) ?? [];
  const out = words.join("").split("").map(Number);
  return Uint8Array.from(out.slice(0, dataLength));
}
