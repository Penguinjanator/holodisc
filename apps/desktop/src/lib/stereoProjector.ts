import { groupFields } from "./layerGroups";
/**
 * macOS-parity Per-View 3D Triangle Mesh Stereo Projector for HoloDisc Desktop (Windows & Linux).
 *
 * Ports `MultiviewProjector.projectStereoParallax` and `DiscComposition.placedSingle` directly:
 * - High-resolution XY-plane twisted Torus + crease-aware smooth vertex normals
 * - Per-pixel barycentric smooth normal interpolation (zero blocky facets)
 * - Direct per-view 3D triangle vertex projection `(x + z * tan(tau) * 1.6, y)` (true self-occlusion & parallax reveal)
 * - Per-view rotating `viewDir` with Cook-Torrance GGX specular glints, Fresnel grazing rim glow,
 *   soft opposing studio fill light, and crisp 0.02 dark-field shadow floor
 * - Burn-master resolution (`320 × 1536` polar grid, `768 × 768` rasterizer) with anti-aliased
 *   2×2 coverage-weighted polar sampling (zero staircase pixel blocks)
 */

import { normalizeMesh, type Mesh } from "@holodisc/optical/multiview";
import { INNER_RADIUS_MM, OUTER_RADIUS_MM } from "@holodisc/optical/params";
import type {
  SpectralTint,
  StudioDocument,
  StudioLayer,
  SymmetryMode,
} from "./studioTypes";
import {
  buildTileRegistrationMesh,
  isTileWallActive,
  slicePlacedMeshesForTile,
  tileEffectiveLight,
  tileLabel,
} from "./tileWall";

export type ProjectorStereoMode = "uprightTopArc" | "sectorUpright" | "sector6" | "tangential";

export const DISC_RIM_MM = 60.0;
export const MACOS_STEREO_PARALLAX_GAIN = 1.6;

export interface BurnMasterOptions {
  radialBins: number;
  angularBins: number;
  rasterSize: number;
}

export const INTERACTIVE_STEREO_OPTIONS: BurnMasterOptions = {
  radialBins: 240,
  angularBins: 960,
  rasterSize: 384,
};

export const BURN_MASTER_OPTIONS: BurnMasterOptions = {
  radialBins: 320,
  angularBins: 1536,
  rasterSize: 768,
};

const TINT_CODE_MAP: Record<SpectralTint, number> = {
  neutral: 0,
  warmGold: 1,
  crimson: 2,
  emerald: 3,
  electricBlue: 4,
  prismSolar: 5,
  prismNebula: 6,
  prismSpectrum: 7,
  prismMotion: 8,
};

// Fast 1024-entry power LUTs for inner pixel shading loop (max error < 0.0005, 5× faster than Math.pow)
const POW_LUT_N = 1024;
const POW_DIFFUSE_LUT = new Float32Array(POW_LUT_N + 1); // x^0.85
const POW_FILL_LUT = new Float32Array(POW_LUT_N + 1); // x^1.15
const POW_FRESNEL_LUT = new Float32Array(POW_LUT_N + 1); // (1-x)^2.5
for (let i = 0; i <= POW_LUT_N; i++) {
  const x = i / POW_LUT_N;
  POW_DIFFUSE_LUT[i] = Math.pow(x, 0.85);
  POW_FILL_LUT[i] = Math.pow(x, 1.15);
  POW_FRESNEL_LUT[i] = Math.pow(1.0 - x, 2.5);
}

/**
 * High-subdivision XY-plane twisted torus matching macOS `MeshGeometry.torus`:
 * lies in the XY plane facing +Z so the ring hole opens cleanly around the hub
 * and the elliptical twisted tube creates dramatic 3D sculptural relief in stereo.
 */
export function buildSmoothTorusMesh(
  segments = 96,
  sides = 32,
  major = 1.0,
  minor = 0.34,
  twist = 2,
): Mesh {
  const pos: number[] = [];
  const idx: number[] = [];
  for (let i = 0; i < segments; i++) {
    const u = (i / segments) * Math.PI * 2;
    const cu = Math.cos(u);
    const su = Math.sin(u);
    const rot = (twist * u) / 2;
    const cr = Math.cos(rot);
    const sr = Math.sin(rot);
    for (let j = 0; j < sides; j++) {
      const v = (j / sides) * Math.PI * 2;
      const ex = minor * Math.cos(v);
      const ey = minor * 0.58 * Math.sin(v);
      const lx = ex * cr - ey * sr;
      const ly = ex * sr + ey * cr;
      const r = major + lx;
      pos.push(r * cu, r * su, ly);
    }
  }
  for (let i = 0; i < segments; i++) {
    const i2 = (i + 1) % segments;
    for (let j = 0; j < sides; j++) {
      const j2 = (j + 1) % sides;
      const a = i * sides + j;
      const b = i2 * sides + j;
      const c = i2 * sides + j2;
      const d = i * sides + j2;
      idx.push(a, b, d, b, c, d);
    }
  }
  return normalizeMesh({
    name: "Torus",
    positions: Float32Array.from(pos),
    indices: Uint32Array.from(idx),
  });
}

const CORNER_NORMAL_CACHE = new WeakMap<Mesh, Float32Array>();

/**
 * Compute crease-aware smooth corner normals (`indices.length * 3` floats, one unit normal per
 * triangle corner). Incident face normals within `creaseAngleDeg` (default 52°) are area-weighted
 * and averaged so curved surfaces (torus, heart, crescent, saturn, imported 3D sculpts) shade
 * silky-smooth while sharp gem/cube facets stay crisp.
 */
export function getCreaseSmoothCornerNormals(mesh: Mesh, creaseAngleDeg = 52): Float32Array {
  const cached = CORNER_NORMAL_CACHE.get(mesh);
  if (cached && cached.length === mesh.indices.length * 3) return cached;

  const pos = mesh.positions;
  const idx = mesh.indices;
  const vertCount = Math.floor(pos.length / 3);
  const triCount = Math.floor(idx.length / 3);
  const cosCrease = Math.cos((creaseAngleDeg * Math.PI) / 180);

  // 1. Face normals (both area-weighted raw and normalized unit)
  const faceRawX = new Float32Array(triCount);
  const faceRawY = new Float32Array(triCount);
  const faceRawZ = new Float32Array(triCount);
  const faceUnitX = new Float32Array(triCount);
  const faceUnitY = new Float32Array(triCount);
  const faceUnitZ = new Float32Array(triCount);

  // Build vertex -> incident triangle adjacency (CSR for zero GC churn)
  const counts = new Uint32Array(vertCount);
  for (let t = 0; t < triCount; t++) {
    const ia = idx[t * 3];
    const ib = idx[t * 3 + 1];
    const ic = idx[t * 3 + 2];
    counts[ia]++;
    counts[ib]++;
    counts[ic]++;

    const ax = pos[ia * 3], ay = pos[ia * 3 + 1], az = pos[ia * 3 + 2];
    const e1x = pos[ib * 3] - ax, e1y = pos[ib * 3 + 1] - ay, e1z = pos[ib * 3 + 2] - az;
    const e2x = pos[ic * 3] - ax, e2y = pos[ic * 3 + 1] - ay, e2z = pos[ic * 3 + 2] - az;
    const nx = e1y * e2z - e1z * e2y;
    const ny = e1z * e2x - e1x * e2z;
    const nz = e1x * e2y - e1y * e2x;
    faceRawX[t] = nx;
    faceRawY[t] = ny;
    faceRawZ[t] = nz;
    const len = Math.hypot(nx, ny, nz);
    if (len > 1e-12) {
      faceUnitX[t] = nx / len;
      faceUnitY[t] = ny / len;
      faceUnitZ[t] = nz / len;
    } else {
      faceUnitZ[t] = 1;
    }
  }

  const offsets = new Uint32Array(vertCount + 1);
  for (let v = 0; v < vertCount; v++) {
    offsets[v + 1] = offsets[v] + counts[v];
  }
  const adj = new Uint32Array(offsets[vertCount]);
  const cursor = new Uint32Array(offsets.subarray(0, vertCount));
  for (let t = 0; t < triCount; t++) {
    adj[cursor[idx[t * 3]]++] = t;
    adj[cursor[idx[t * 3 + 1]]++] = t;
    adj[cursor[idx[t * 3 + 2]]++] = t;
  }

  // 2. Accumulate smooth corner normals within crease threshold
  const out = new Float32Array(idx.length * 3);
  for (let t = 0; t < triCount; t++) {
    const ux = faceUnitX[t];
    const uy = faceUnitY[t];
    const uz = faceUnitZ[t];
    for (let k = 0; k < 3; k++) {
      const corner = t * 3 + k;
      const v = idx[corner];
      const start = offsets[v];
      const end = offsets[v + 1];
      let sx = 0;
      let sy = 0;
      let sz = 0;
      for (let p = start; p < end; p++) {
        const ot = adj[p];
        const dot = ux * faceUnitX[ot] + uy * faceUnitY[ot] + uz * faceUnitZ[ot];
        if (dot >= cosCrease) {
          sx += faceRawX[ot];
          sy += faceRawY[ot];
          sz += faceRawZ[ot];
        }
      }
      const len = Math.hypot(sx, sy, sz);
      if (len > 1e-12) {
        out[corner * 3] = sx / len;
        out[corner * 3 + 1] = sy / len;
        out[corner * 3 + 2] = sz / len;
      } else {
        out[corner * 3] = ux;
        out[corner * 3 + 1] = uy;
        out[corner * 3 + 2] = uz;
      }
    }
  }

  CORNER_NORMAL_CACHE.set(mesh, out);
  return out;
}

export interface PlacedMeshMm {
  /** World-space triangle vertex positions in disc millimetres (length = triCount * 9). */
  triPositions: Float32Array;
  /** World-space smooth corner unit normals (length = triCount * 9). */
  triNormals: Float32Array;
  triCount: number;
  tintCode: number;
  isText: boolean;
  /** 8-bit stereo view visibility mask (0xFF = all views, 0x03 = views 0-1, 0xC0 = views 6-7). */
  stereoViewMask: number;
  /**
   * Optional rigid clockwise tangential unit axis `[+sin(ca), -cos(ca)]` for radial / kaleidoscope
   * ring copies so every triangle in copy #k tilts strictly left↔right with zero curvature fanning.
   */
  instanceAxis?: [number, number];
}

export interface DiscArcBendPlacement {
  radiusMm: number;
  centerAngleDeg: number;
  curveStrength: number;
  flipForBottomArc?: boolean;
  arcSpanDeg?: number;
}

/**
 * Exact 1:1 TypeScript port of macOS `MeshGeometry.bendMeshOntoDiscArc`:
 * wraps local `(x, y, z)` mm coordinates (+X tangential reading direction, +Y radial up, +Z height)
 * onto the circular BD-R disc arc at `(radiusMm, centerAngleDeg)` with `curveStrength ∈ [0, 1]`.
 */
export function bendPointOntoDiscArc(
  x: number,
  y: number,
  z: number,
  placement: DiscArcBendPlacement,
  xScale = 1.0,
): [number, number, number] {
  const R = Math.max(placement.radiusMm, 1e-3);
  const a0 = (placement.centerAngleDeg * Math.PI) / 180;
  const s = Math.min(1, Math.max(0, placement.curveStrength));
  const flip = Boolean(placement.flipForBottomArc);
  const invR = 1.0 / R;
  const rHatX = Math.cos(a0);
  const rHatY = Math.sin(a0);
  const readX = flip ? -rHatY : rHatY;
  const readY = flip ? rHatX : -rHatX;
  const upX = flip ? -rHatX : rHatX;
  const upY = flip ? -rHatY : rHatY;

  const xs = x * xScale;
  if (s <= 1e-9) {
    return [rHatX * R + readX * xs + upX * y, rHatY * R + readY * xs + upY * y, z];
  }
  const theta = flip ? a0 + xs * invR : a0 - xs * invR;
  const r = flip ? R - y : R + y;
  const arcX = Math.cos(theta) * r;
  const arcY = Math.sin(theta) * r;
  if (s >= 1.0 - 1e-9) {
    return [arcX, arcY, z];
  }
  const flatX = rHatX * R + readX * xs + upX * y;
  const flatY = rHatY * R + readY * xs + upY * y;
  const oneMinusS = 1.0 - s;
  return [flatX * oneMinusS + arcX * s, flatY * oneMinusS + arcY * s, z];
}

function recomputeBentTriangleNormals(triPositions: Float32Array, triCount: number): Float32Array {
  const out = new Float32Array(triCount * 9);
  for (let t = 0; t < triCount; t++) {
    const b = t * 9;
    const e1x = triPositions[b + 3] - triPositions[b];
    const e1y = triPositions[b + 4] - triPositions[b + 1];
    const e1z = triPositions[b + 5] - triPositions[b + 2];
    const e2x = triPositions[b + 6] - triPositions[b];
    const e2y = triPositions[b + 7] - triPositions[b + 1];
    const e2z = triPositions[b + 8] - triPositions[b + 2];
    let nx = e1y * e2z - e1z * e2y;
    let ny = e1z * e2x - e1x * e2z;
    let nz = e1x * e2y - e1y * e2x;
    const len = Math.hypot(nx, ny, nz) || 1;
    nx /= len;
    ny /= len;
    nz /= len;
    for (let k = 0; k < 3; k++) {
      out[b + k * 3] = nx;
      out[b + k * 3 + 1] = ny;
      out[b + k * 3 + 2] = nz;
    }
  }
  return out;
}

export interface SymmetryInstance {
  angleDeg: number;
  groupRotationDeg?: number;
  mirrorX: boolean;
  flipArc: boolean;
  rotationDeg: number;
}

function normalizeAngleDeg(deg: number): number {
  const m = deg % 360;
  return m < 0 ? m + 360 : m;
}

function signedDeltaDeg(angle: number, origin: number): number {
  let d = (angle - origin) % 360;
  if (d > 180) d -= 360;
  if (d <= -180) d += 360;
  return d;
}

function angularDistanceDeg(a: number, b: number): number {
  return Math.abs(signedDeltaDeg(a, b));
}

/**
 * Exact macOS `DiscLayer.symmetryInstances` parity (`DiscComposition.swift:378-467`):
 * mirrors local X, negates per-copy `rotationDeg`, propagates `flipArc`, supports up to 12 radial
 * copies and `2 * folds` kaleidoscope pairs, applies `symmetrySpacing`, and deduplicates within 0.5°.
 */
export function expandLayerSymmetry(
  angleDeg: number,
  mode: SymmetryMode,
  repeatCount: number,
  spacing: number,
  rotationDeg = 0,
): SymmetryInstance[] {
  const a = normalizeAngleDeg(angleDeg);
  const r = rotationDeg;
  const n = normalizeAngleDeg;
  const s = Math.max(0.15, Math.min(1.5, Number.isFinite(spacing) ? spacing : 1.0));
  const isDefaultSpacing = Math.abs(s - 1.0) < 1e-6;

  let raw: SymmetryInstance[];
  switch (mode) {
    case "none":
      raw = [{ angleDeg: a, mirrorX: false, flipArc: false, rotationDeg: r }];
      break;
    case "mirrorX": {
      if (isDefaultSpacing) {
        raw = [
          { angleDeg: a, mirrorX: false, flipArc: false, rotationDeg: r },
          { angleDeg: n(180 - a), mirrorX: true, flipArc: false, rotationDeg: -r },
        ];
      } else {
        const axis = a <= 180 ? 90.0 : 270.0;
        const d = Math.min(89.5, Math.max(-89.5, signedDeltaDeg(a, axis) * s));
        const a1 = n(axis + d);
        raw = [
          { angleDeg: a1, mirrorX: false, flipArc: false, rotationDeg: r },
          { angleDeg: n(180 - a1), mirrorX: true, flipArc: false, rotationDeg: -r },
        ];
      }
      break;
    }
    case "mirrorY": {
      if (isDefaultSpacing) {
        raw = [
          { angleDeg: a, mirrorX: false, flipArc: false, rotationDeg: r },
          { angleDeg: n(-a), mirrorX: true, flipArc: true, rotationDeg: -r },
        ];
      } else {
        const axis = a <= 90 || a >= 270 ? 0.0 : 180.0;
        const d = Math.min(89.5, Math.max(-89.5, signedDeltaDeg(a, axis) * s));
        const a1 = n(axis + d);
        raw = [
          { angleDeg: a1, mirrorX: false, flipArc: false, rotationDeg: r },
          { angleDeg: n(-a1), mirrorX: true, flipArc: true, rotationDeg: -r },
        ];
      }
      break;
    }
    case "quad": {
      if (isDefaultSpacing) {
        raw = [
          { angleDeg: a, mirrorX: false, flipArc: false, rotationDeg: r },
          { angleDeg: n(180 - a), mirrorX: true, flipArc: false, rotationDeg: -r },
          { angleDeg: n(-a), mirrorX: true, flipArc: true, rotationDeg: -r },
          { angleDeg: n(180 + a), mirrorX: false, flipArc: true, rotationDeg: r },
        ];
      } else {
        const axis = a <= 180 ? 90.0 : 270.0;
        const d = Math.min(88.5, Math.max(-88.5, signedDeltaDeg(a, axis) * s));
        const a1 = n(axis + d);
        raw = [
          { angleDeg: a1, mirrorX: false, flipArc: false, rotationDeg: r },
          { angleDeg: n(180 - a1), mirrorX: true, flipArc: false, rotationDeg: -r },
          { angleDeg: n(-a1), mirrorX: true, flipArc: true, rotationDeg: -r },
          { angleDeg: n(180 + a1), mirrorX: false, flipArc: true, rotationDeg: r },
        ];
      }
      break;
    }
    case "radial": {
      const count = Math.max(1, Math.min(12, Math.round(repeatCount)));
      const radialSpacing = Math.min(1.0, s);
      const step = (360.0 / count) * radialSpacing;
      raw = [];
      for (let k = 0; k < count; k++) {
        raw.push({ angleDeg: n(a + k * step), mirrorX: false, flipArc: false, rotationDeg: r });
      }
      break;
    }
    case "kaleidoscope": {
      const folds = Math.max(2, Math.min(8, Math.round(repeatCount)));
      const step = 360.0 / folds;
      const half = step * 0.5;
      let aEff = a;
      if (!isDefaultSpacing) {
        const foldIndex = Math.floor(a / step);
        const local = a - foldIndex * step;
        const wedgeCenter = local <= half ? 0.0 : step;
        const delta = local - wedgeCenter;
        const scaled = Math.min(half - 0.8, Math.max(-(half - 0.8), delta * s));
        aEff = n(foldIndex * step + wedgeCenter + scaled);
      }
      raw = [];
      for (let k = 0; k < folds; k++) {
        raw.push({ angleDeg: n(aEff + k * step), mirrorX: false, flipArc: false, rotationDeg: r });
        raw.push({ angleDeg: n(k * step - aEff), mirrorX: true, flipArc: false, rotationDeg: -r });
      }
      break;
    }
  }

  const out: SymmetryInstance[] = [];
  for (const inst of raw) {
    if (!out.some((prev) => angularDistanceDeg(prev.angleDeg, inst.angleDeg) < 0.5)) {
      out.push(inst);
    }
  }
  return out;
}

// Expand local mirrors before rotating a group. Rotating the seed first would
// reflect each copy about the original global axis and split the design apart.
export function placedInstances(layer: StudioLayer): SymmetryInstance[] {
  if (layer.fillMode === "cover" && layer.kind !== "curvedText3D") {
    return [{ angleDeg: layer.angleDeg, mirrorX: false, flipArc: false, rotationDeg: layer.rotationDeg }];
  }
  const base = expandLayerSymmetry(layer.angleDeg, layer.symmetryMode, layer.repeatCount, layer.symmetrySpacing, layer.rotationDeg);
  const { groupRepeatCount: count = 1, groupSpacing: spacing = 1 } = groupFields(layer);
  if (count === 1) return base;
  const result = [...base];
  for (let k = 1; k < count; k++) {
    const groupRotationDeg = k * 360 / count * spacing;
    for (const instance of base) {
      const angleDeg = normalizeAngleDeg(instance.angleDeg + groupRotationDeg);
      if (!result.some(other => angularDistanceDeg(other.angleDeg, angleDeg) < 0.5)) {
        result.push({ ...instance, angleDeg, groupRotationDeg });
      }
    }
  }
  return result;
}

function isRadialArray(layer: StudioLayer): boolean {
  return Boolean(layer.groupId && (layer.groupRepeatCount ?? 1) >= 2) ||
    ((layer.symmetryMode === "radial" || layer.symmetryMode === "kaleidoscope") && layer.repeatCount >= 2);
}

/**
 * Place all visible 3D model layers into physical disc millimetres `(xMm, yMm, zMm)`
 * matching macOS `DiscComposition.placedSingle` (`zScale = baseCoverScale * min(1.5, coverZoom) * 0.20 * depthScale`)
 * with straddling Z centered at `zOffsetMm` so white-light focus stays razor sharp while
 * maximizing true binocular depth relief.
 */
export function placeModelLayersMm(
  doc: StudioDocument,
  resolveShapeMesh: (layer: StudioLayer) => Mesh & { normals?: Float32Array },
  anchorAtBase = false,
): PlacedMeshMm[] {
  const placed: PlacedMeshMm[] = [];
  const visible = doc.layers.filter((l) => l.isVisible && l.kind === "model3D");

  for (const layer of visible) {
    const mesh = resolveShapeMesh(layer);
    const pos = mesh.positions;
    const idx = mesh.indices;
    const triCount = Math.floor(idx.length / 3);
    if (triCount === 0) continue;

    // Preserve baked camera-space vertex normals (e.g. Nano Banana 3 normal-guided relief or HDM1)
    // matching macOS MeshGeometry.swift:117-130, otherwise compute crease-aware smooth corner normals.
    const bakedVertNormals =
      mesh.normals && mesh.normals.length === pos.length ? mesh.normals : null;
    const cornerNormals = bakedVertNormals ? null : getCreaseSmoothCornerNormals(mesh);
    const tintCode = TINT_CODE_MAP[layer.spectralTint] ?? 0;
    const stereoViewMask = layer.stereoViewMask === undefined ? 0xff : layer.stereoViewMask & 0xff;

    const yaw = (layer.yaw3DDeg * Math.PI) / 180;
    const pitch = (layer.pitch3DDeg * Math.PI) / 180;
    const roll = (layer.roll3DDeg * Math.PI) / 180;
    const cy = Math.cos(yaw), sy = Math.sin(yaw);
    const cp = Math.cos(pitch), sp = Math.sin(pitch);
    const cr = Math.cos(roll), sr = Math.sin(roll);

    const rotEuler = (x: number, y: number, z: number): [number, number, number] => {
      // macOS eulerRotation4x4 order: Rz(roll) * Rx(pitch) * Ry(yaw)
      const x1 = x * cy + z * sy;
      const z1 = -x * sy + z * cy;
      const y2 = y * cp - z1 * sp;
      const z2 = y * sp + z1 * cp;
      const x3 = x1 * cr - y2 * sr;
      const y3 = x1 * sr + y2 * cr;
      return [x3, y3, z2];
    };

    const instances = placedInstances(layer);

    for (const inst of instances) {
      const mx = inst.mirrorX ? -1 : 1;
      const rotZRad = (inst.rotationDeg * Math.PI) / 180;

      // Rotate all vertices once into Euler space to measure exact bounds
      const vertCount = Math.floor(pos.length / 3);
      const rPos = new Float32Array(vertCount * 3);
      let loX = Infinity, loY = Infinity, loZ = Infinity;
      let hiX = -Infinity, hiY = -Infinity, hiZ = -Infinity;
      for (let i = 0; i < vertCount; i++) {
        const [rx, ry, rz] = rotEuler(pos[i * 3] * mx, pos[i * 3 + 1], pos[i * 3 + 2]);
        rPos[i * 3] = rx;
        rPos[i * 3 + 1] = ry;
        rPos[i * 3 + 2] = rz;
        if (rx < loX) loX = rx;
        if (rx > hiX) hiX = rx;
        if (ry < loY) loY = ry;
        if (ry > hiY) hiY = ry;
        if (rz < loZ) loZ = rz;
        if (rz > hiZ) hiZ = rz;
      }

      const cx = (loX + hiX) * 0.5;
      const cyMid = (loY + hiY) * 0.5;
      const cz = anchorAtBase ? loZ : (loZ + hiZ) * 0.5;
      const sizeX = Math.max(1e-4, hiX - loX);
      const sizeY = Math.max(1e-4, hiY - loY);

      let xyScale: number;
      let zScale: number;
      let orientRad: number;
      let txMm: number;
      let tyMm: number;

      if (layer.fillMode === "cover") {
        const minSide = Math.max(1e-4, Math.min(sizeX, sizeY));
        const baseCoverScale = (2.0 * OUTER_RADIUS_MM) / minSide;
        const coverZoom = Math.max(0.25, layer.coverZoom);
        xyScale = baseCoverScale * coverZoom;
        // Exact macOS DiscComposition.swift:600 proportional sculptural Z scale:
        // gives ~12–16 mm straddling depth across full disc while staying inside white-light sharp focus.
        zScale = baseCoverScale * Math.min(1.5, coverZoom) * 0.20 * Math.max(0.05, layer.depthScale);
        orientRad = rotZRad;
        txMm = layer.coverOffsetXMm;
        tyMm = layer.coverOffsetYMm;
      } else {
        const s = Math.max(2, layer.scale);
        xyScale = s;
        zScale = s * Math.max(0.05, layer.depthScale);
        const ca = (inst.angleDeg * Math.PI) / 180;
        txMm = layer.radiusMm * Math.cos(ca);
        tyMm = layer.radiusMm * Math.sin(ca);
        // Match macOS DiscComposition.swift:644 radial orientation for all ring placements.
        orientRad = ca - Math.PI / 2 + rotZRad;
      }

      const cosO = Math.cos(orientRad);
      const sinO = Math.sin(orientRad);
      const zOff = layer.zOffsetMm;

      // Normal scale inverse-transpose approximation: keep organic 3D surface curvature crisp
      // without squashing smooth shading on cover-mode models (matches macOS orthogonalized normal basis).
      const triPositions = new Float32Array(triCount * 9);
      let triNormals = new Float32Array(triCount * 9);
      const shouldBendArc =
        layer.fillMode !== "cover" &&
        layer.curveAroundDisc &&
        Math.max(0, Math.min(1, layer.curveStrength)) > 1e-4;
      const arcBend: DiscArcBendPlacement | null = shouldBendArc
        ? {
            radiusMm: layer.radiusMm,
            centerAngleDeg: inst.angleDeg,
            curveStrength: Math.max(0, Math.min(1, layer.curveStrength)),
            flipForBottomArc: false,
          }
        : null;
      const cosR = Math.cos(rotZRad);
      const sinR = Math.sin(rotZRad);

      for (let t = 0; t < triCount; t++) {
        for (let k = 0; k < 3; k++) {
          const corner = t * 3 + k;
          const v = idx[corner];
          const px0 = (rPos[v * 3] - cx) * xyScale;
          const py0 = (rPos[v * 3 + 1] - cyMid) * xyScale;
          const pz0 = (rPos[v * 3 + 2] - cz) * zScale + zOff;

          const dst = corner * 3;
          if (arcBend) {
            const lx = px0 * cosR - py0 * sinR;
            const ly = px0 * sinR + py0 * cosR;
            const [bx, by, bz] = bendPointOntoDiscArc(lx, ly, pz0, arcBend);
            triPositions[dst] = bx;
            triPositions[dst + 1] = by;
            triPositions[dst + 2] = bz;
          } else {
            const wx = px0 * cosO - py0 * sinO + txMm;
            const wy = px0 * sinO + py0 * cosO + tyMm;
            triPositions[dst] = wx;
            triPositions[dst + 1] = wy;
            triPositions[dst + 2] = pz0;
          }

          // Rotate smooth corner or baked camera-space normal with the orthogonalized Euler + Z-orientation basis.
          // Note: `srcNx * mx` already reflects the normal across local X when `inst.mirrorX` is true;
          // never double-negate `(wnx, wny, wnz)` or front +Z normals flip inward.
          const srcNx = bakedVertNormals ? bakedVertNormals[v * 3] : cornerNormals![dst];
          const srcNy = bakedVertNormals ? bakedVertNormals[v * 3 + 1] : cornerNormals![dst + 1];
          const srcNz = bakedVertNormals ? bakedVertNormals[v * 3 + 2] : cornerNormals![dst + 2];
          const [rnx, rny, rnz] = rotEuler(srcNx * mx, srcNy, srcNz);
          const wnx = rnx * cosO - rny * sinO;
          const wny = rnx * sinO + rny * cosO;
          const wnz = rnz;
          const nLen = Math.hypot(wnx, wny, wnz) || 1;
          triNormals[dst] = wnx / nLen;
          triNormals[dst + 1] = wny / nLen;
          triNormals[dst + 2] = wnz / nLen;
        }
      }

      if (arcBend && !bakedVertNormals) {
        // Recalculate bent surface normals matching macOS `bendMeshOntoDiscArc`
        triNormals = recomputeBentTriangleNormals(triPositions, triCount);
      }

      const isRadialRing =
        layer.fillMode !== "cover" &&
        isRadialArray(layer);
      const instCa = (inst.angleDeg * Math.PI) / 180;
      placed.push({
        triPositions,
        triNormals,
        triCount,
        tintCode,
        isText: false,
        stereoViewMask,
        instanceAxis: isRadialRing ? [Math.sin(instCa), -Math.cos(instCa)] : undefined,
      });
    }
  }

  return placed;
}

const EXTRUDED_TEXT_CACHE = new Map<string, PlacedMeshMm[]>();

/**
 * True 3D Beveled Extruded Curved Text generator (macOS `CurvedText3D` parity):
 * rasterizes glyphs with exact font/weight/tracking onto a high-res offscreen canvas,
 * builds a chamfered signed-distance 3D bevel crown + extruded vertical side walls
 * (`extrusionDepthMm`, `bevelMm`), bends every vertex onto the circular disc arc via
 * `bendPointOntoDiscArc`, and emits genuine `PlacedMeshMm` triangles into the stereo projector.
 */
export function extrudeCurvedTextLayersMm(doc: StudioDocument): PlacedMeshMm[] {
  if (typeof document === "undefined") return [];
  const visibleText = doc.layers.filter((l) => l.isVisible && l.kind === "curvedText3D" && l.text);
  if (visibleText.length === 0) return [];

  const out: PlacedMeshMm[] = [];
  for (const layer of visibleText) {
    const spec = layer.text!;
    const text = spec.text.trim();
    if (!text) continue;

    const tintCode = TINT_CODE_MAP[layer.spectralTint] ?? 0;
    const stereoViewMask = layer.stereoViewMask === undefined ? 0xff : layer.stereoViewMask & 0xff;
    const cacheKey = JSON.stringify([
      text,
      spec.fontFamily,
      spec.fontStyle ?? "600",
      spec.fontSizeMm,
      spec.trackingEm,
      spec.extrusionDepthMm,
      spec.bevelMm ?? 0.12,
      spec.arcSpanDeg ?? null,
      spec.flipForBottomArc,
      layer.radiusMm,
      layer.angleDeg,
      layer.rotationDeg,
      layer.depthScale,
      layer.zOffsetMm,
      layer.curveAroundDisc,
      layer.curveStrength,
      layer.symmetryMode,
      layer.repeatCount,
      layer.symmetrySpacing,
      layer.groupId, layer.groupRepeatCount, layer.groupSpacing,
      tintCode,
      stereoViewMask,
    ]);
    const cached = EXTRUDED_TEXT_CACHE.get(cacheKey);
    if (cached) {
      out.push(...cached);
      continue;
    }

    // 1. Measure & render crisp glyphs onto an offscreen canvas at ~8 px/mm
    const pxPerMm = 8.0;
    const fontPx = Math.max(16, spec.fontSizeMm * pxPerMm);
    const weight = spec.fontStyle ?? "600";
    const fontCss = `${weight} ${fontPx}px "${spec.fontFamily}", "Segoe UI", sans-serif`;

    const measureCanvas = document.createElement("canvas");
    const mctx = measureCanvas.getContext("2d");
    if (!mctx) continue;
    mctx.font = fontCss;
    const chars = Array.from(text);
    const trackPx = fontPx * (spec.trackingEm ?? 0.08);
    const widths = chars.map((ch) => mctx.measureText(ch).width);
    const totalAdvancePx =
      widths.reduce((a, b) => a + b, 0) + Math.max(0, chars.length - 1) * trackPx;

    const padPx = Math.ceil(fontPx * 0.45);
    const cw = Math.min(1024, Math.max(32, Math.ceil(totalAdvancePx + padPx * 2)));
    const ch = Math.min(256, Math.max(24, Math.ceil(fontPx * 1.65)));
    measureCanvas.width = cw;
    measureCanvas.height = ch;

    const ctx = measureCanvas.getContext("2d");
    if (!ctx) continue;
    ctx.clearRect(0, 0, cw, ch);
    ctx.font = fontCss;
    ctx.fillStyle = "#ffffff";
    ctx.textAlign = "center";
    ctx.textBaseline = "middle";

    let cursorX = (cw - totalAdvancePx) * 0.5;
    for (let i = 0; i < chars.length; i++) {
      ctx.fillText(chars[i], cursorX + widths[i] * 0.5, ch * 0.5);
      cursorX += widths[i] + trackPx;
    }

    const img = ctx.getImageData(0, 0, cw, ch).data;
    // Downsample to crisp 3D extrusion grid (~3.5 cells/mm, capped to keep triangle budget snappy)
    const step = Math.max(1, Math.ceil(cw / 260));
    const gw = Math.max(8, Math.floor(cw / step));
    const gh = Math.max(6, Math.floor(ch / step));
    const cellMm = step / pxPerMm;

    const mask = new Uint8Array(gw * gh);
    const dist = new Float32Array(gw * gh);
    let anyMask = false;
    for (let gy = 0; gy < gh; gy++) {
      const sy = Math.min(ch - 1, Math.floor((gy + 0.5) * step));
      for (let gx = 0; gx < gw; gx++) {
        const sx = Math.min(cw - 1, Math.floor((gx + 0.5) * step));
        const a = img[(sy * cw + sx) * 4 + 3];
        if (a >= 96) {
          mask[gy * gw + gx] = 1;
          dist[gy * gw + gx] = 999;
          anyMask = true;
        }
      }
    }
    if (!anyMask) continue;

    // 2-pass Chamfer distance transform inside glyph silhouette for smooth 3D bevel slope
    for (let gy = 0; gy < gh; gy++) {
      for (let gx = 0; gx < gw; gx++) {
        const i = gy * gw + gx;
        if (!mask[i]) continue;
        let d = dist[i];
        if (gx === 0 || gy === 0 || gx === gw - 1 || gy === gh - 1) {
          d = 0.5;
        } else {
          if (!mask[i - 1] || !mask[i - gw]) d = 0.5;
          else {
            d = Math.min(d, dist[i - 1] + 1, dist[i - gw] + 1, dist[i - gw - 1] + 1.414);
          }
        }
        dist[i] = d;
      }
    }
    for (let gy = gh - 1; gy >= 0; gy--) {
      for (let gx = gw - 1; gx >= 0; gx--) {
        const i = gy * gw + gx;
        if (!mask[i]) continue;
        let d = dist[i];
        if (gx < gw - 1 && gy < gh - 1) {
          if (!mask[i + 1] || !mask[i + gw]) d = Math.min(d, 0.5);
          else {
            d = Math.min(d, dist[i + 1] + 1, dist[i + gw] + 1, dist[i + gw + 1] + 1.414);
          }
        }
        dist[i] = d;
      }
    }

    const extrusionH = Math.max(0.25, (spec.extrusionDepthMm || 1.2) * Math.max(0.1, layer.depthScale));
    const bevelPx = Math.max(0.6, ((spec.bevelMm ?? 0.14) / cellMm));
    const halfW = (gw * cellMm) * 0.5;
    const halfH = (gh * cellMm) * 0.5;
    // Match macOS CurvedText3D.swift:483-486 + DiscComposition.swift:577-583: anchor back face at zOffsetMm.
    const zBase = layer.zOffsetMm;

    // Heightfield vertex grid (gw+1) × (gh+1) for front beveled cap + vertical side walls
    const vxN = gw + 1;
    const vyN = gh + 1;
    const zFront = new Float32Array(vxN * vyN);
    for (let vy = 0; vy < vyN; vy++) {
      for (let vx = 0; vx < vxN; vx++) {
        let sumD = 0;
        let cnt = 0;
        for (let dy = -1; dy <= 0; dy++) {
          const cyi = vy + dy;
          if (cyi < 0 || cyi >= gh) continue;
          for (let dx = -1; dx <= 0; dx++) {
            const cxi = vx + dx;
            if (cxi < 0 || cxi >= gw) continue;
            const di = dist[cyi * gw + cxi];
            if (mask[cyi * gw + cxi]) {
              sumD += di;
              cnt++;
            }
          }
        }
        if (cnt > 0) {
          const avgD = sumD / cnt;
          const bevelT = Math.min(1, avgD / bevelPx);
          // Rounded convex bevel profile so GGX specular catches every letter rim
          const crown = 0.55 + 0.45 * Math.sqrt(bevelT);
          zFront[vy * vxN + vx] = zBase + extrusionH * crown;
        } else {
          zFront[vy * vxN + vx] = zBase;
        }
      }
    }

    const instances = placedInstances(layer);
    const layerMeshes: PlacedMeshMm[] = [];
    const textWidthMm = Math.max(1, totalAdvancePx / pxPerMm);
    const xScale =
      spec.arcSpanDeg && spec.arcSpanDeg > 1
        ? ((spec.arcSpanDeg * Math.PI) / 180) * Math.max(12, layer.radiusMm) / textWidthMm
        : 1.0;

    for (const inst of instances) {
      const arcPlacement: DiscArcBendPlacement = {
        radiusMm: layer.radiusMm,
        centerAngleDeg: inst.angleDeg,
        curveStrength: layer.curveAroundDisc ? Math.max(0, Math.min(1, layer.curveStrength)) : 0,
        // Match macOS DiscComposition.swift:541-542: never mirror curved text backwards; toggle bottom-arc flip instead.
        flipForBottomArc: inst.flipArc ? !spec.flipForBottomArc : spec.flipForBottomArc,
      };
      const rotRad = (inst.rotationDeg * Math.PI) / 180;
      const cosR = Math.cos(rotRad);
      const sinR = Math.sin(rotRad);
      const posList: number[] = [];

      const pushTri = (
        a: [number, number, number],
        b: [number, number, number],
        c: [number, number, number],
      ) => {
        posList.push(a[0], a[1], a[2], b[0], b[1], b[2], c[0], c[1], c[2]);
      };

      const localToDisc = (vx: number, vy: number, z: number): [number, number, number] => {
        const rx0 = vx * cellMm - halfW;
        const ry0 = halfH - vy * cellMm;
        const lx = rx0 * cosR - ry0 * sinR;
        const ly = rx0 * sinR + ry0 * cosR;
        return bendPointOntoDiscArc(lx, ly, z, arcPlacement, xScale);
      };

      for (let gy = 0; gy < gh; gy++) {
        for (let gx = 0; gx < gw; gx++) {
          if (!mask[gy * gw + gx]) continue;
          const v00 = gy * vxN + gx;
          const v10 = v00 + 1;
          const v01 = v00 + vxN;
          const v11 = v01 + 1;

          const p00 = localToDisc(gx, gy, zFront[v00]);
          const p10 = localToDisc(gx + 1, gy, zFront[v10]);
          const p01 = localToDisc(gx, gy + 1, zFront[v01]);
          const p11 = localToDisc(gx + 1, gy + 1, zFront[v11]);

          // Front beveled face
          pushTri(p00, p01, p11);
          pushTri(p00, p11, p10);

          // Extruded 3D side walls on silhouette boundaries
          if (gx === 0 || !mask[gy * gw + gx - 1]) {
            const b00 = localToDisc(gx, gy, zBase);
            const b01 = localToDisc(gx, gy + 1, zBase);
            pushTri(p00, b00, b01);
            pushTri(p00, b01, p01);
          }
          if (gx === gw - 1 || !mask[gy * gw + gx + 1]) {
            const b10 = localToDisc(gx + 1, gy, zBase);
            const b11 = localToDisc(gx + 1, gy + 1, zBase);
            pushTri(p10, p11, b11);
            pushTri(p10, b11, b10);
          }
          if (gy === 0 || !mask[(gy - 1) * gw + gx]) {
            const b00 = localToDisc(gx, gy, zBase);
            const b10 = localToDisc(gx + 1, gy, zBase);
            pushTri(p00, p10, b10);
            pushTri(p00, b10, b00);
          }
          if (gy === gh - 1 || !mask[(gy + 1) * gw + gx]) {
            const b01 = localToDisc(gx, gy + 1, zBase);
            const b11 = localToDisc(gx + 1, gy + 1, zBase);
            pushTri(p01, b01, b11);
            pushTri(p01, b11, p11);
          }
        }
      }

      const triCount = Math.floor(posList.length / 9);
      if (triCount > 0) {
        const triPositions = Float32Array.from(posList);
        const triNormals = recomputeBentTriangleNormals(triPositions, triCount);
        const isRadialRing =
          isRadialArray(layer);
        const instCa = (inst.angleDeg * Math.PI) / 180;
        layerMeshes.push({
          triPositions,
          triNormals,
          triCount,
          tintCode,
          isText: true,
          stereoViewMask,
          instanceAxis: isRadialRing ? [Math.sin(instCa), -Math.cos(instCa)] : undefined,
        });
      }
    }

    if (EXTRUDED_TEXT_CACHE.size > 48) EXTRUDED_TEXT_CACHE.clear();
    EXTRUDED_TEXT_CACHE.set(cacheKey, layerMeshes);
    out.push(...layerMeshes);
  }

  return out;
}

export interface RasterizedViewSurface {
  rasterSize: number;
  shade: Float32Array;
  depth: Float32Array;
  tint: Uint8Array;
  owner: Uint8Array;
}

/** Static eight-view BD relief only. Flat art and the other optical presets retain their own lighting. */
export function usesFullBandLighting(doc: StudioDocument): boolean {
  return doc.format === "bdr" && doc.renderStyle === "stereoParallax3D" &&
    doc.stereoViewPreset === "continuousFullBand8";
}

const GGX_ALPHA2 = 0.28 * 0.28;
const GGX_SCALE = GGX_ALPHA2 * (1 / Math.PI);

function shadeSurface(
  key: number, fill: number, half: number, fresnel: number, isText: boolean,
): number {
  const ndotl = Math.max(0, Math.min(1, key));
  const ndoth = Math.max(0, Math.min(1, half));
  const denom = ndoth * ndoth * (GGX_ALPHA2 - 1) + 1;
  const ggxD = GGX_SCALE / (denom * denom + 1e-9);
  const ggxSpec = Math.min(1, ggxD * 0.28 * (0.25 + 0.75 * ndotl));
  const diffuse = POW_DIFFUSE_LUT[(ndotl * POW_LUT_N + 0.5) | 0];
  if (isText) {
    return Math.min(1, Math.max(0.42, 0.46 + 0.34 * diffuse + 0.20 * ggxSpec + 0.22 * fresnel));
  }
  const ndotFill = Math.max(0, Math.min(1, fill));
  const fillDiffuse = POW_FILL_LUT[(ndotFill * POW_LUT_N + 0.5) | 0];
  return Math.min(1, Math.max(0.02, 0.02 + 0.64 * diffuse + 0.22 * fillDiffuse + 0.34 * ggxSpec + 0.28 * fresnel));
}

/**
 * Rasterize all placed 3D meshes into a single stereo camera view at `tauDeg` tilt angle.
 * Uses per-pixel smooth normal interpolation, per-view rotating `viewDir`, Cook-Torrance GGX
 * specular glints, Fresnel grazing rim boost, soft studio fill light, and crisp 0.02 shadow floor.
 */
export function rasterizePlacedMeshesForView(
  placed: PlacedMeshMm[],
  rasterSize: number,
  tauDeg: number,
  lightElevationDeg: number,
  lightAzimuthDeg: number,
  projectionMode: ProjectorStereoMode = "uprightTopArc",
  stereoSectorCount = 6,
  stereoParallaxGain = MACOS_STEREO_PARALLAX_GAIN,
  viewIdx = -1,
  balanceSidewalls = false,
): RasterizedViewSurface {
  const G = Math.max(64, rasterSize);
  const extent = DISC_RIM_MM;
  const pxScale = (G - 1) / (2.0 * extent);

  const shade = new Float32Array(G * G);
  const depth = new Float32Array(G * G).fill(-1e9);
  const tint = new Uint8Array(G * G);
  const owner = new Uint8Array(G * G).fill(255);

  const el = (lightElevationDeg * Math.PI) / 180;
  const az = (lightAzimuthDeg * Math.PI) / 180;
  let Lx = Math.cos(el) * Math.cos(az);
  let Ly = Math.cos(el) * Math.sin(az);
  let Lz = Math.sin(el);
  const lLen = Math.hypot(Lx, Ly, Lz) || 1;
  Lx /= lLen;
  Ly /= lLen;
  Lz /= lLen;

  // Soft opposing fill light (matches macOS MultiviewProjector.swift:642)
  let Fx = -0.65 * Lx;
  let Fy = 0.35 * Math.max(0.25, Math.abs(Ly));
  let Fz = Math.max(0.70, Lz + 0.35);
  const fLen = Math.hypot(Fx, Fy, Fz) || 1;
  Fx /= fLen;
  Fy /= fLen;
  Fz /= fLen;

  const tauRad = (tauDeg * Math.PI) / 180;
  const tanTauGain = Math.tan(tauRad) * stereoParallaxGain;
  const sinTau = Math.sin(tauRad);
  const cosTau = Math.cos(tauRad);

  const uprightVx = -sinTau;
  const uprightVy = 0.0;
  const uprightVz = cosTau;
  let uprightHx = Lx + uprightVx;
  let uprightHy = Ly + uprightVy;
  let uprightHz = Lz + uprightVz;
  const uhLen = Math.hypot(uprightHx, uprightHy, uprightHz) || 1;
  uprightHx /= uhLen;
  uprightHy /= uhLen;
  uprightHz /= uhLen;

  const sectorCount = Math.max(1, Math.round(stereoSectorCount));
  const sectorStep = (Math.PI * 2) / sectorCount;

  // Reflect the key in each copy's local horizontal axis. Rotation preserves
  // the half-vector length, so its normalization is shared by the whole view.
  const mirrorHalfInv = 1 / (Math.hypot(-Lx - sinTau, Ly, Lz + cosTau) || 1);

  for (let li = 0; li < placed.length && li < 255; li++) {
    const pm = placed[li];
    if (viewIdx >= 0 && viewIdx < 8 && (pm.stereoViewMask & (1 << viewIdx)) === 0) continue;
    const tp = pm.triPositions;
    const tn = pm.triNormals;
    const triCount = pm.triCount;
    const tintByte = pm.tintCode;
    const isText = pm.isText;
    // Prism Motion uses view-specific highlights even inside a static project.
    const balanceLayer = balanceSidewalls && tintByte !== TINT_CODE_MAP.prismMotion;

    for (let t = 0; t < triCount; t++) {
      const b0 = t * 9;
      const pax = tp[b0], pay = tp[b0 + 1], paz = tp[b0 + 2];
      const pbx = tp[b0 + 3], pby = tp[b0 + 4], pbz = tp[b0 + 5];
      const pcx = tp[b0 + 6], pcy = tp[b0 + 7], pcz = tp[b0 + 8];

      let ax: number, ay: number, bx: number, by: number, cx: number, cy: number;
      let axisX = 1, axisY = 0;
      let Vx = uprightVx, Vy = uprightVy, Vz = uprightVz;
      let tLx = Lx, tLy = Ly, tLz = Lz;
      let tFx = Fx, tFy = Fy, tFz = Fz;
      let Hx = uprightHx, Hy = uprightHy, Hz = uprightHz;

      if (projectionMode === "uprightTopArc") {
        ax = (pax + paz * tanTauGain + extent) * pxScale;
        ay = (pay + extent) * pxScale;
        bx = (pbx + pbz * tanTauGain + extent) * pxScale;
        by = (pby + extent) * pxScale;
        cx = (pcx + pcz * tanTauGain + extent) * pxScale;
        cy = (pcy + extent) * pxScale;
      } else if (projectionMode === "sectorUpright" || projectionMode === "sector6") {
        const centX = (pax + pbx + pcx) / 3;
        const centY = (pay + pby + pcy) / 3;
        const phi = Math.atan2(centY, centX);
        // Anchor sector centers at 12 o'clock (π/2) so 12:00 and 6:00 never sit on a seam.
        const anchor = Math.PI / 2;
        const angleC = anchor + Math.round((phi - anchor) / sectorStep) * sectorStep;
        const hx = Math.sin(angleC);
        const hy = -Math.cos(angleC);
        axisX = hx; axisY = hy;
        const ux = -hy;
        const uy = hx;
        const shx = hx * tanTauGain;
        const shy = hy * tanTauGain;
        ax = (pax + paz * shx + extent) * pxScale;
        ay = (pay + paz * shy + extent) * pxScale;
        bx = (pbx + pbz * shx + extent) * pxScale;
        by = (pby + pbz * shy + extent) * pxScale;
        cx = (pcx + pcz * shx + extent) * pxScale;
        cy = (pcy + pcz * shy + extent) * pxScale;
        tLx = Lx * hx + Ly * ux;
        tLy = Lx * hy + Ly * uy;
        tFx = Fx * hx + Fy * ux;
        tFy = Fx * hy + Fy * uy;
        Vx = -hx * sinTau;
        Vy = -hy * sinTau;
        Vz = cosTau;
        const vLen = Math.hypot(Vx, Vy, Vz) || 1;
        Vx /= vLen; Vy /= vLen; Vz /= vLen;
        Hx = tLx + Vx; Hy = tLy + Vy; Hz = tLz + Vz;
        const hLen = Math.hypot(Hx, Hy, Hz) || 1;
        Hx /= hLen; Hy /= hLen; Hz /= hLen;
      } else {
        // Clockwise tangential projection: (+y/r, -x/r) = (+sin θ, -cos θ), matching (+1, 0) at
        // 12 o'clock and rotating cleanly around 360° so every radial copy tilts left↔right.
        const rigid = pm.instanceAxis;
        let chx: number, chy: number;
        if (rigid) {
          chx = rigid[0];
          chy = rigid[1];
          const shx = chx * tanTauGain;
          const shy = chy * tanTauGain;
          ax = (pax + paz * shx + extent) * pxScale;
          ay = (pay + paz * shy + extent) * pxScale;
          bx = (pbx + pbz * shx + extent) * pxScale;
          by = (pby + pbz * shy + extent) * pxScale;
          cx = (pcx + pcz * shx + extent) * pxScale;
          cy = (pcy + pcz * shy + extent) * pxScale;
        } else {
          const centX = (pax + pbx + pcx) / 3;
          const centY = (pay + pby + pcy) / 3;
          const prc = Math.hypot(centX, centY);
          chx = prc > 1e-6 ? centY / prc : 1;
          chy = prc > 1e-6 ? -centX / prc : 0;

          const pra = Math.hypot(pax, pay);
          const tax = pra > 1e-6 ? pay / pra : 1, tay = pra > 1e-6 ? -pax / pra : 0;
          ax = (pax + tax * paz * tanTauGain + extent) * pxScale;
          ay = (pay + tay * paz * tanTauGain + extent) * pxScale;

          const prb = Math.hypot(pbx, pby);
          const tbx = prb > 1e-6 ? pby / prb : 1, tby = prb > 1e-6 ? -pbx / prb : 0;
          bx = (pbx + tbx * pbz * tanTauGain + extent) * pxScale;
          by = (pby + tby * pbz * tanTauGain + extent) * pxScale;

          const prcc = Math.hypot(pcx, pcy);
          const tcx = prcc > 1e-6 ? pcy / prcc : 1, tcy = prcc > 1e-6 ? -pcx / prcc : 0;
          cx = (pcx + tcx * pcz * tanTauGain + extent) * pxScale;
          cy = (pcy + tcy * pcz * tanTauGain + extent) * pxScale;
        }

        axisX = chx; axisY = chy;
        const ux = -chy;
        const uy = chx;
        tLx = Lx * chx + Ly * ux;
        tLy = Lx * chy + Ly * uy;
        tFx = Fx * chx + Fy * ux;
        tFy = Fx * chy + Fy * uy;
        Vx = -chx * sinTau;
        Vy = -chy * sinTau;
        Vz = cosTau;
        const vLen = Math.hypot(Vx, Vy, Vz) || 1;
        Vx /= vLen; Vy /= vLen; Vz /= vLen;
        Hx = tLx + Vx; Hy = tLy + Vy; Hz = tLz + Vz;
        const hLen = Math.hypot(Hx, Hy, Hz) || 1;
        Hx /= hLen; Hy /= hLen; Hz /= hLen;
      }

      const minX = Math.max(0, Math.floor(Math.min(ax, bx, cx)));
      const maxX = Math.min(G - 1, Math.ceil(Math.max(ax, bx, cx)));
      if (minX > maxX) continue;
      const minY = Math.max(0, Math.floor(Math.min(ay, by, cy)));
      const maxY = Math.min(G - 1, Math.ceil(Math.max(ay, by, cy)));
      if (minY > maxY) continue;

      const area = (bx - ax) * (cy - ay) - (cx - ax) * (by - ay);
      if (Math.abs(area) <= 1e-9) continue;

      const invArea = 1.0 / area;
      const dw0dx = (by - cy) * invArea;
      const dw0dy = (cx - bx) * invArea;
      const dw1dx = (cy - ay) * invArea;
      const dw1dy = (ax - cx) * invArea;

      let w0Row = ((bx - minX) * (cy - minY) - (cx - minX) * (by - minY)) * invArea;
      let w1Row = ((cx - minX) * (ay - minY) - (ax - minX) * (cy - minY)) * invArea;

      const n0x = tn[b0], n0y = tn[b0 + 1], n0z = tn[b0 + 2];
      const n1x = tn[b0 + 3], n1y = tn[b0 + 4], n1z = tn[b0 + 5];
      const n2x = tn[b0 + 6], n2y = tn[b0 + 7], n2z = tn[b0 + 8];

      for (let py = minY; py <= maxY; py++) {
        let w0 = w0Row;
        let w1 = w1Row;
        const rowBase = py * G;
        for (let px = minX; px <= maxX; px++) {
          const w2 = 1.0 - w0 - w1;
          if (w0 >= -1e-5 && w1 >= -1e-5 && w2 >= -1e-5) {
            const z = w0 * paz + w1 * pbz + w2 * pcz;
            const k = rowBase + px;
            if (z > depth[k]) {
              // Per-pixel smooth Phong normal interpolation
              let nx = w0 * n0x + w1 * n1x + w2 * n2x;
              let ny = w0 * n0y + w1 * n1y + w2 * n2y;
              let nz = w0 * n0z + w1 * n1z + w2 * n2z;
              const nLen = Math.hypot(nx, ny, nz);
              if (nLen > 1e-8) {
                const invN = 1.0 / nLen;
                nx *= invN;
                ny *= invN;
                nz *= invN;
              } else {
                nx = 0; ny = 0; nz = 1;
              }
              // Keep grazing silhouette normals smoothly facing the viewer without hard sign-flips
              // on (nx, ny) that create dark crease slivers along curved rims.
              const rawNdotV = nx * Vx + ny * Vy + nz * Vz;
              if (rawNdotV < 0) {
                if (rawNdotV < -0.35) {
                  // Genuine back-face of an open 2-sided shell: flip cleanly
                  nx = -nx;
                  ny = -ny;
                  nz = -nz;
                } else {
                  // Grazing curved rim: project onto front view hemisphere smoothly
                  const push = 0.02 - rawNdotV;
                  nx += push * Vx;
                  ny += push * Vy;
                  nz += push * Vz;
                  const gLen = Math.hypot(nx, ny, nz) || 1;
                  nx /= gLen;
                  ny /= gLen;
                  nz /= gLen;
                }
              }

              const key = nx * tLx + ny * tLy + nz * tLz;
              const fill = nx * tFx + ny * tFy + nz * tFz;
              const view = nx * Vx + ny * Vy + nz * Vz;
              const half = nx * Hx + ny * Hy + nz * Hz;
              const ndotv = Math.max(0, Math.min(1, view));
              const fresnel = POW_FRESNEL_LUT[(ndotv * POW_LUT_N + 0.5) | 0];
              let lit = shadeSurface(key, fill, half, fresnel, isText);
              if (balanceLayer && Math.abs(nz) < 0.7) {
                // A raking key can make equal-depth walls look twice as deep on one side.
                // Reflect both lights, keeping the same eye and the same visible surface.
                // Average *after* the nonlinear response, fully at grazing angles, then
                // taper smoothly to the authored lighting on the face of the object.
                const twiceHorizontal = 2 * (nx * axisX + ny * axisY);
                const mirrorKey = key - Lx * twiceHorizontal;
                const mirrorFill = fill - Fx * twiceHorizontal;
                const mirrorHalf = (mirrorKey + view) * mirrorHalfInv;
                const mirror = shadeSurface(mirrorKey, mirrorFill, mirrorHalf, fresnel, isText);
                const t = Math.max(0, (Math.abs(nz) - 0.3) / 0.4);
                lit += 0.5 * (1 - t * t * (3 - 2 * t)) * (mirror - lit);
              }

              depth[k] = z;
              shade[k] = lit;
              tint[k] = tintByte;
              owner[k] = li;
            }
          }
          w0 += dw0dx;
          w1 += dw1dx;
        }
        w0Row += dw0dy;
        w1Row += dw1dy;
      }
    }
  }

  return { rasterSize: G, shade, depth, tint, owner };
}

/**
 * Sample a rasterized view surface onto a polar `(radialBins × angularBins)` grid using
 * 2×2 coverage-weighted bilinear filtering so silhouette edges are anti-aliased and interior
 * gradients stay silky-smooth with zero nearest-neighbor staircase blocks.
 */
export function sampleViewSurfaceToPolar(
  surface: RasterizedViewSurface,
  radialBins: number,
  angularBins: number,
  cosTable: Float64Array,
  sinTable: Float64Array,
  rMinMm = INNER_RADIUS_MM,
  rMaxMm = OUTER_RADIUS_MM,
): {
  brightness: Float32Array;
  depth: Float32Array;
  tint: Uint8Array;
  owner: Uint8Array;
} {
  const G = surface.rasterSize;
  const extent = DISC_RIM_MM;
  const pxScale = (G - 1) / (2.0 * extent);
  const total = radialBins * angularBins;
  const brightness = new Float32Array(total);
  const depth = new Float32Array(total);
  const tint = new Uint8Array(total);
  const owner = new Uint8Array(total).fill(255);

  const sShade = surface.shade;
  const sDepth = surface.depth;
  const sTint = surface.tint;
  const sOwner = surface.owner;
  const maxIdx = G - 1;
  const rSpan = rMaxMm - rMinMm;

  for (let ri = 0; ri < radialBins; ri++) {
    const r = rMinMm + ((ri + 0.5) / radialBins) * rSpan;
    const rowBase = ri * angularBins;
    for (let ai = 0; ai < angularBins; ai++) {
      const fx = (r * cosTable[ai] + extent) * pxScale;
      const fy = (r * sinTable[ai] + extent) * pxScale;
      const x0 = Math.max(0, Math.min(maxIdx, Math.floor(fx)));
      const y0 = Math.max(0, Math.min(maxIdx, Math.floor(fy)));
      const x1 = Math.min(maxIdx, x0 + 1);
      const y1 = Math.min(maxIdx, y0 + 1);
      const tx = Math.max(0, Math.min(1, fx - x0));
      const ty = Math.max(0, Math.min(1, fy - y0));

      const w00 = (1 - tx) * (1 - ty);
      const w10 = tx * (1 - ty);
      const w01 = (1 - tx) * ty;
      const w11 = tx * ty;

      const p00 = y0 * G + x0;
      const p10 = y0 * G + x1;
      const p01 = y1 * G + x0;
      const p11 = y1 * G + x1;

      let cov = 0;
      let sumB = 0;
      let sumZ = 0;
      let bestW = -1;
      let bestP = p00;

      if (sOwner[p00] !== 255) {
        cov += w00;
        sumB += w00 * sShade[p00];
        sumZ += w00 * sDepth[p00];
        if (w00 > bestW) { bestW = w00; bestP = p00; }
      }
      if (sOwner[p10] !== 255) {
        cov += w10;
        sumB += w10 * sShade[p10];
        sumZ += w10 * sDepth[p10];
        if (w10 > bestW) { bestW = w10; bestP = p10; }
      }
      if (sOwner[p01] !== 255) {
        cov += w01;
        sumB += w01 * sShade[p01];
        sumZ += w01 * sDepth[p01];
        if (w01 > bestW) { bestW = w01; bestP = p01; }
      }
      if (sOwner[p11] !== 255) {
        cov += w11;
        sumB += w11 * sShade[p11];
        sumZ += w11 * sDepth[p11];
        if (w11 > bestW) { bestW = w11; bestP = p11; }
      }

      if (cov > 0.12) {
        const c = rowBase + ai;
        // Anti-aliased silhouette coverage: interior (cov == 1) is pure bilinear shade;
        // silhouette boundary smoothly tapers brightness across the sub-pixel edge.
        brightness[c] = sumB;
        depth[c] = sumZ / cov;
        tint[c] = sTint[bestP];
        owner[c] = sOwner[bestP];
      }
    }
  }

  return { brightness, depth, tint, owner };
}

export interface StereoProjectionResult {
  radialBins: number;
  angularBins: number;
  rMinMm: number;
  rMaxMm: number;
  kViews: number;
  viewBright: Float32Array[];
  viewDepth: Float32Array[];
  viewTint: Uint8Array[];
  viewOwner: Uint8Array[];
  centerBrightness: Float32Array;
  centerDepth: Float32Array;
  centerTint: Uint8Array;
}

/**
 * Project all visible layers (true per-view 3D triangle rasterization for 3D models + Z-shifted
 * compositing for any 2D image/curved text layers) across all `viewAnglesDeg`.
 */
export function projectStereoParallaxViews(
  doc: StudioDocument,
  viewAnglesDeg: number[],
  resolveShapeMesh: (layer: StudioLayer) => Mesh,
  options: {
    radialBins: number;
    angularBins: number;
    rasterSize: number;
    projectionMode?: ProjectorStereoMode;
    stereoSectorCount?: number;
    stereoParallaxGain?: number;
    balanceSidewalls?: boolean;
    /** Optional pre-composed non-3D layer field (curvedText3D / image2D) to overlay with stereo shift. */
    nonModelField?: {
      field: Float32Array;
      depthMap: Float32Array;
      tintMap: Uint8Array;
      radialBins: number;
      angularBins: number;
      rMinMm: number;
      rMaxMm: number;
    } | null;
    /** Optional explicit tile override when burning/rendering a specific tile of a multi-disc wall. */
    tileOverride?: { col: number; row: number } | null;
  },
): StereoProjectionResult {
  const { radialBins, angularBins, rasterSize } = options;
  const wallGrid = isTileWallActive(doc.tileGrid) ? doc.tileGrid : null;
  const tileCol = options.tileOverride?.col ?? wallGrid?.activeCol ?? 0;
  const tileRow = options.tileOverride?.row ?? wallGrid?.activeRow ?? 0;
  // Multi-disc walls hang upright in a unified grid, so horizontal Top-Arc parallax keeps seams continuous.
  const projectionMode = wallGrid ? "uprightTopArc" : (options.projectionMode ?? "uprightTopArc");
  const stereoSectorCount = options.stereoSectorCount ?? 6;
  const stereoParallaxGain = options.stereoParallaxGain ?? MACOS_STEREO_PARALLAX_GAIN;
  const kViews = viewAnglesDeg.length;
  const rMinMm = INNER_RADIUS_MM;
  const rMaxMm = OUTER_RADIUS_MM;
  const totalCells = radialBins * angularBins;

  const cosTable = new Float64Array(angularBins);
  const sinTable = new Float64Array(angularBins);
  const twoPi = Math.PI * 2;
  for (let ai = 0; ai < angularBins; ai++) {
    const th = ((ai + 0.5) / angularBins) * twoPi;
    cosTable[ai] = Math.cos(th);
    sinTable[ai] = Math.sin(th);
  }

  let placed = [
    ...placeModelLayersMm(doc, resolveShapeMesh),
    ...extrudeCurvedTextLayersMm(doc),
  ];
  let effectiveLightEl = doc.lightElevationDeg;
  let effectiveLightAz = doc.lightAzimuthDeg;
  if (wallGrid) {
    placed = slicePlacedMeshesForTile(placed, wallGrid, tileCol, tileRow);
    const regMesh = buildTileRegistrationMesh(tileLabel(tileCol, tileRow), wallGrid.registrationMarks);
    if (regMesh) placed.push(regMesh);
    const spot = tileEffectiveLight(
      wallGrid,
      tileCol,
      tileRow,
      doc.lightAzimuthDeg,
      doc.lightElevationDeg,
    );
    effectiveLightAz = spot.lightAzimuthDeg;
    effectiveLightEl = spot.lightElevationDeg;
  }

  const viewBright: Float32Array[] = [];
  const viewDepth: Float32Array[] = [];
  const viewTint: Uint8Array[] = [];
  const viewOwner: Uint8Array[] = [];

  for (let v = 0; v < kViews; v++) {
    const surf = rasterizePlacedMeshesForView(
      placed,
      rasterSize,
      viewAnglesDeg[v],
      effectiveLightEl,
      effectiveLightAz,
      projectionMode,
      stereoSectorCount,
      stereoParallaxGain,
      v,
      options.balanceSidewalls ?? (kViews === 8 && usesFullBandLighting(doc)),
    );
    const sampled = sampleViewSurfaceToPolar(
      surf,
      radialBins,
      angularBins,
      cosTable,
      sinTable,
      rMinMm,
      rMaxMm,
    );
    viewBright.push(sampled.brightness);
    viewDepth.push(sampled.depth);
    viewTint.push(sampled.tint);
    viewOwner.push(sampled.owner);
  }

  // Composite any non-3D layers (curvedText3D, image2D) with true Z-shifted stereo parallax
  const nm = options.nonModelField;
  if (nm && nm.field.length === nm.radialBins * nm.angularBins) {
    const nmRMin = nm.rMinMm;
    const nmRSpan = Math.max(1e-6, nm.rMaxMm - nmRMin);
    const rSpan = rMaxMm - rMinMm;
    const sectorStep = twoPi / Math.max(1, Math.round(stereoSectorCount));
    const tanGains = viewAnglesDeg.map((deg) => Math.tan((deg * Math.PI) / 180) * stereoParallaxGain);

    for (let ri = 0; ri < nm.radialBins; ri++) {
      const rMm = nmRMin + ((ri + 0.5) / nm.radialBins) * nmRSpan;
      const srcRow = ri * nm.angularBins;
      for (let ai = 0; ai < nm.angularBins; ai++) {
        const srcCell = srcRow + ai;
        const bSrc = nm.field[srcCell];
        if (bSrc < 0.05) continue;
        const pz = Math.max(-10, Math.min(10, nm.depthMap[srcCell]));
        const tintSrc = nm.tintMap[srcCell] ?? 0;
        const th = ((ai + 0.5) / nm.angularBins) * twoPi;
        const px = rMm * Math.cos(th);
        const py = rMm * Math.sin(th);

        let hx = 1.0;
        let hy = 0.0;
        if (projectionMode === "sectorUpright" || projectionMode === "sector6") {
          const anchor = Math.PI / 2;
          const angleC = anchor + Math.round((Math.atan2(py, px) - anchor) / sectorStep) * sectorStep;
          hx = Math.sin(angleC);
          hy = -Math.cos(angleC);
        } else if (projectionMode === "tangential") {
          const pr = Math.hypot(px, py);
          if (pr > 1e-6) {
            hx = py / pr;
            hy = -px / pr;
          }
        }

        for (let v = 0; v < kViews; v++) {
          const shift = pz * tanGains[v];
          const qx = px + hx * shift;
          const qy = py + hy * shift;
          const qr = Math.hypot(qx, qy);
          if (qr < rMinMm || qr >= rMaxMm) continue;
          const rf = ((qr - rMinMm) / rSpan) * radialBins - 0.5;
          let qth = Math.atan2(qy, qx);
          if (qth < 0) qth += twoPi;
          const af = (qth / twoPi) * angularBins - 0.5;
          const r0 = Math.floor(rf);
          const a0 = Math.floor(af);
          const vb = viewBright[v];
          const vd = viewDepth[v];
          const vt = viewTint[v];
          const vo = viewOwner[v];
          for (let dr = 0; dr <= 1; dr++) {
            const dri = r0 + dr;
            if (dri < 0 || dri >= radialBins) continue;
            const dstRow = dri * angularBins;
            for (let da = 0; da <= 1; da++) {
              const dai = ((a0 + da) % angularBins + angularBins) % angularBins;
              const dst = dstRow + dai;
              if (vo[dst] === 255 || pz >= vd[dst]) {
                vd[dst] = pz;
                vb[dst] = Math.max(vb[dst], bSrc);
                vt[dst] = tintSrc;
                vo[dst] = 250;
              }
            }
          }
        }
      }
    }
  }

  // Center-view summary for preview / fallback fieldU8
  const centerIdx = Math.floor(kViews / 2);
  const centerBrightness = new Float32Array(viewBright[centerIdx]);
  const centerDepth = new Float32Array(viewDepth[centerIdx]);
  const centerTint = new Uint8Array(viewTint[centerIdx]);
  if (kViews % 2 === 0) {
    for (let c = 0; c < totalCells; c++) {
      if (viewOwner[centerIdx][c] === 255) {
        for (let f = 0; f < kViews; f++) {
          if (viewOwner[f][c] !== 255) {
            centerDepth[c] = viewDepth[f][c];
            centerTint[c] = viewTint[f][c];
            break;
          }
        }
      }
    }
  }

  return {
    radialBins,
    angularBins,
    rMinMm,
    rMaxMm,
    kViews,
    viewBright,
    viewDepth,
    viewTint,
    viewOwner,
    centerBrightness,
    centerDepth,
    centerTint,
  };
}
