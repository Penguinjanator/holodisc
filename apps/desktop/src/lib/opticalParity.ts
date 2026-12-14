import { auditParallax, type ParallaxReport } from "./parallax";
import { CD_CALIBRATION_SPOKE } from "@holodisc/optical/cd";
/**
 * Phase 2 Optical & Studio Parity Module for HoloDisc Desktop (Windows & Linux).
 *
 * 1:1 TypeScript port of the macOS HoloDiscCore / HoloDiscMac studio engines:
 * - All 13 macOS Parametric 3D Shapes (+ Cube & Crystal) matching ShapeLibrary.swift
 * - All 11 macOS Starter Templates matching DiscEditing.swift
 * - Multiview Stereo Parallax, Sculpted 3D & Tilt Animation FISTA Solver matching
 *   TiltAnimationSolver.swift, MultiviewProjector.swift & HybridISOWriter.swift (CHoloDiscFast LUTs)
 * - Multi-format 3D & Gaussian Splat Parsers: binary glTF 2.0 (.glb), ASCII/binary .ply,
 *   32-byte .splat, and watertight photo heightfield depth-relief meshes
 * - Mixtape Curator blueprints matching MixtapeCurator.swift
 * - Curated 80+ Google Fonts catalog & dynamic stylesheet loader matching GoogleFontLibrary.swift
 */

import { solveGratingCell } from "@holodisc/optical/gratingSolver";
import { normalizeMesh, type Mesh } from "@holodisc/optical/multiview";
import { CHANNEL_BIT_LENGTH_NM } from "@holodisc/optical/params";
import {
  composeStudioField,
  createCurvedTextLayer,
  createShapeLayer,
  getBuiltInShapeMesh,
  meshToObjText,
  type ComposedStudioField,
} from "./studioEngine";
import {
  BURN_MASTER_OPTIONS,
  MACOS_STEREO_PARALLAX_GAIN,
  projectStereoParallaxViews,
} from "./stereoProjector";
import type {
  ShapeId,
  SpectralTint,
  StudioDocument,
  StudioLayer,
} from "./studioTypes";

// ============================================================================
// 1. Extended Parametric 3D Shape Library (All 13 macOS Shapes + Cube & Crystal)
// ============================================================================

export type TriangleMesh = Mesh & {
  normals?: Float32Array;
};

export type ExtendedShapeId =
  | ShapeId
  | "lightningBolt"
  | "tetrahedron"
  | "cube"
  | "octahedron"
  | "dodecahedron"
  | "icosahedron";

export interface ExtendedShapeMeta {
  id: ExtendedShapeId;
  label: string;
  isPlatonicSolid: boolean;
  category: "standard" | "platonic";
}

export const EXTENDED_SHAPES: readonly ExtendedShapeMeta[] = [
  { id: "star", label: "Star", isPlatonicSolid: false, category: "standard" },
  { id: "heart", label: "Heart", isPlatonicSolid: false, category: "standard" },
  { id: "crescent", label: "Crescent", isPlatonicSolid: false, category: "standard" },
  { id: "saturn", label: "Saturn + Ring", isPlatonicSolid: false, category: "standard" },
  { id: "crystal", label: "Crystal", isPlatonicSolid: false, category: "standard" },
  { id: "torus", label: "Torus", isPlatonicSolid: false, category: "standard" },
  { id: "lightningBolt", label: "Lightning Bolt", isPlatonicSolid: false, category: "standard" },
  { id: "sealRing", label: "Seal Ring", isPlatonicSolid: false, category: "standard" },
  { id: "cubeCrystal", label: "Cube & Crystal", isPlatonicSolid: false, category: "standard" },
  { id: "tetrahedron", label: "Tetrahedron", isPlatonicSolid: true, category: "platonic" },
  { id: "cube", label: "Cube", isPlatonicSolid: true, category: "platonic" },
  { id: "octahedron", label: "Octahedron", isPlatonicSolid: true, category: "platonic" },
  { id: "dodecahedron", label: "Dodecahedron", isPlatonicSolid: true, category: "platonic" },
  { id: "icosahedron", label: "Icosahedron", isPlatonicSolid: true, category: "platonic" },
] as const;

type Vec2 = [number, number];
type Vec3 = [number, number, number];

function signedArea2D(poly: readonly Vec2[]): number {
  let area = 0;
  for (let i = 0; i < poly.length; i++) {
    const j = (i + 1) % poly.length;
    area += poly[i][0] * poly[j][1] - poly[j][0] * poly[i][1];
  }
  return area * 0.5;
}

function earClip2D(poly: readonly Vec2[]): Array<[number, number, number]> {
  const remaining: number[] = poly.map((_, idx) => idx);
  const out: Array<[number, number, number]> = [];
  const cross = (a: Vec2, b: Vec2, c: Vec2) =>
    (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]);
  const inside = (p: Vec2, a: Vec2, b: Vec2, c: Vec2) =>
    cross(a, b, p) >= 0 && cross(b, c, p) >= 0 && cross(c, a, p) >= 0;

  let guard = 0;
  const maxGuard = poly.length * poly.length + 16;
  while (remaining.length > 3 && guard < maxGuard) {
    guard += 1;
    let clipped = false;
    for (let k = 0; k < remaining.length; k++) {
      const ia = remaining[(k + remaining.length - 1) % remaining.length];
      const ib = remaining[k];
      const ic = remaining[(k + 1) % remaining.length];
      const a = poly[ia];
      const b = poly[ib];
      const c = poly[ic];
      if (cross(a, b, c) <= 1e-9) continue;
      let blocked = false;
      for (const i of remaining) {
        if (i !== ia && i !== ib && i !== ic && inside(poly[i], a, b, c)) {
          blocked = true;
          break;
        }
      }
      if (blocked) continue;
      out.push([ia, ib, ic]);
      remaining.splice(k, 1);
      clipped = true;
      break;
    }
    if (!clipped) break;
  }
  if (remaining.length >= 3) {
    for (let k = 1; k < remaining.length - 1; k++) {
      out.push([remaining[0], remaining[k], remaining[k + 1]]);
    }
  }
  return out;
}

function extrudePolygon(outline: readonly Vec2[], halfDepth: number, name: string): TriangleMesh {
  const poly: Vec2[] = signedArea2D(outline) < 0 ? [...outline].reverse() : [...outline];
  const n = poly.length;
  const pos: number[] = [];
  for (const [x, y] of poly) pos.push(x, y, halfDepth);
  for (const [x, y] of poly) pos.push(x, y, -halfDepth);

  const idx: number[] = [];
  for (const [a, b, c] of earClip2D(poly)) {
    idx.push(a, b, c);
    idx.push(n + a, n + c, n + b);
  }
  for (let i = 0; i < n; i++) {
    const j = (i + 1) % n;
    const fi = i;
    const fj = j;
    const bi = n + i;
    const bj = n + j;
    idx.push(bi, bj, fj, bi, fj, fi);
  }
  return {
    name,
    positions: Float32Array.from(pos),
    indices: Uint32Array.from(idx),
  };
}

function extrudeAnnulus(
  outer: readonly Vec2[],
  inner: readonly Vec2[],
  halfDepth: number,
  name: string,
): TriangleMesh {
  const n = outer.length;
  const o: Vec2[] = signedArea2D(outer) < 0 ? [...outer].reverse() : [...outer];
  const h: Vec2[] = signedArea2D(outer) < 0 ? [...inner].reverse() : [...inner];
  const pos: number[] = [];
  for (const [x, y] of o) pos.push(x, y, halfDepth);
  for (const [x, y] of h) pos.push(x, y, halfDepth);
  for (const [x, y] of o) pos.push(x, y, -halfDepth);
  for (const [x, y] of h) pos.push(x, y, -halfDepth);

  const fo = 0;
  const fi = n;
  const bo = 2 * n;
  const bi = 3 * n;
  const idx: number[] = [];
  for (let i = 0; i < n; i++) {
    const j = (i + 1) % n;
    idx.push(fo + i, fo + j, fi + j, fo + i, fi + j, fi + i);
    idx.push(bo + i, bi + j, bo + j, bo + i, bi + i, bi + j);
    idx.push(bo + i, bo + j, fo + j, bo + i, fo + j, fo + i);
    idx.push(bi + i, fi + j, bi + j, bi + i, fi + i, fi + j);
  }
  return {
    name,
    positions: Float32Array.from(pos),
    indices: Uint32Array.from(idx),
  };
}

function appendMeshParts(name: string, parts: readonly TriangleMesh[]): TriangleMesh {
  let totalPos = 0;
  let totalIdx = 0;
  for (const p of parts) {
    totalPos += p.positions.length;
    totalIdx += p.indices.length;
  }
  const positions = new Float32Array(totalPos);
  const indices = new Uint32Array(totalIdx);
  let posOff = 0;
  let idxOff = 0;
  let vertBase = 0;
  for (const p of parts) {
    positions.set(p.positions, posOff);
    for (let i = 0; i < p.indices.length; i++) {
      indices[idxOff + i] = p.indices[i] + vertBase;
    }
    posOff += p.positions.length;
    idxOff += p.indices.length;
    vertBase += p.positions.length / 3;
  }
  return { name, positions, indices };
}

function convexPolyhedron(vertices: readonly Vec3[], faces: readonly number[][], name: string): TriangleMesh {
  const pos: number[] = [];
  for (const [x, y, z] of vertices) pos.push(x, y, z);
  const idx: number[] = [];

  for (const face of faces) {
    if (face.length < 3) continue;
    const ordered = [...face];
    let cx = 0;
    let cy = 0;
    let cz = 0;
    for (const vi of ordered) {
      cx += vertices[vi][0];
      cy += vertices[vi][1];
      cz += vertices[vi][2];
    }
    cx /= ordered.length;
    cy /= ordered.length;
    cz /= ordered.length;

    const p0 = vertices[ordered[0]];
    const p1 = vertices[ordered[1]];
    const p2 = vertices[ordered[2]];
    const e1x = p1[0] - p0[0];
    const e1y = p1[1] - p0[1];
    const e1z = p1[2] - p0[2];
    const e2x = p2[0] - p0[0];
    const e2y = p2[1] - p0[1];
    const e2z = p2[2] - p0[2];
    const nx = e1y * e2z - e1z * e2y;
    const ny = e1z * e2x - e1x * e2z;
    const nz = e1x * e2y - e1y * e2x;
    if (nx * cx + ny * cy + nz * cz < 0) {
      ordered.reverse();
    }
    for (let k = 1; k < ordered.length - 1; k++) {
      idx.push(ordered[0], ordered[k], ordered[k + 1]);
    }
  }
  return { name, positions: Float32Array.from(pos), indices: Uint32Array.from(idx) };
}

function subdivideFlatWatertight(mesh: TriangleMesh): TriangleMesh {
  const pos: number[] = Array.from(mesh.positions);
  const midpointCache = new Map<string, number>();

  const midpoint = (a: number, b: number): number => {
    const key = a < b ? `${a}_${b}` : `${b}_${a}`;
    const existing = midpointCache.get(key);
    if (existing !== undefined) return existing;
    const idx = pos.length / 3;
    pos.push(
      0.5 * (pos[a * 3] + pos[b * 3]),
      0.5 * (pos[a * 3 + 1] + pos[b * 3 + 1]),
      0.5 * (pos[a * 3 + 2] + pos[b * 3 + 2]),
    );
    midpointCache.set(key, idx);
    return idx;
  };

  const nextIndices: number[] = [];
  for (let t = 0; t + 2 < mesh.indices.length; t += 3) {
    const a = mesh.indices[t];
    const b = mesh.indices[t + 1];
    const c = mesh.indices[t + 2];
    const ab = midpoint(a, b);
    const bc = midpoint(b, c);
    const ca = midpoint(c, a);
    nextIndices.push(a, ab, ca, ab, b, bc, ca, bc, c, ab, bc, ca);
  }
  return {
    name: mesh.name,
    positions: Float32Array.from(pos),
    indices: Uint32Array.from(nextIndices),
  };
}

function lightningBoltMesh(): TriangleMesh {
  const outline: Vec2[] = [
    [0.18, 1.0],
    [-0.52, -0.08],
    [-0.06, -0.08],
    [-0.3, -1.0],
    [0.56, 0.2],
    [0.08, 0.2],
    [0.42, 1.0],
  ];
  return normalizeMesh(extrudePolygon(outline, 0.15, "Lightning Bolt"));
}

function scallopedSealRingMesh(lobes = 16, samples = 128, inner = 0.6, depth = 0.24): TriangleMesh {
  const outer: Vec2[] = [];
  const hole: Vec2[] = [];
  for (let i = 0; i < samples; i++) {
    const a = (i / samples) * Math.PI * 2;
    const r = 0.92 + 0.08 * Math.cos(lobes * a);
    outer.push([r * Math.cos(a), r * Math.sin(a)]);
    hole.push([inner * Math.cos(a), inner * Math.sin(a)]);
  }
  return normalizeMesh(extrudeAnnulus(outer, hole, depth * 0.5, "Seal Ring"));
}

function tetrahedronMesh(): TriangleMesh {
  const s89 = Math.sqrt(8 / 9);
  const s29 = Math.sqrt(2 / 9);
  const s23 = Math.sqrt(2 / 3);
  const verts: Vec3[] = [
    [0, 0, 1],
    [s89, 0, -1 / 3],
    [-s29, s23, -1 / 3],
    [-s29, -s23, -1 / 3],
  ];
  const faces = [
    [0, 1, 2],
    [0, 2, 3],
    [0, 3, 1],
    [1, 3, 2],
  ];
  return normalizeMesh(subdivideFlatWatertight(convexPolyhedron(verts, faces, "Tetrahedron")));
}

function boxMesh(halfWidth: number, halfHeight: number, halfDepth: number, name: string): TriangleMesh {
  const verts: Vec3[] = [
    [-halfWidth, -halfHeight, -halfDepth],
    [halfWidth, -halfHeight, -halfDepth],
    [halfWidth, halfHeight, -halfDepth],
    [-halfWidth, halfHeight, -halfDepth],
    [-halfWidth, -halfHeight, halfDepth],
    [halfWidth, -halfHeight, halfDepth],
    [halfWidth, halfHeight, halfDepth],
    [-halfWidth, halfHeight, halfDepth],
  ];
  const faces = [
    [4, 5, 6, 7],
    [0, 3, 2, 1],
    [1, 2, 6, 5],
    [0, 4, 7, 3],
    [3, 7, 6, 2],
    [0, 1, 5, 4],
  ];
  return convexPolyhedron(verts, faces, name);
}

function cubeMesh(): TriangleMesh {
  return normalizeMesh(boxMesh(1, 1, 1, "Cube"));
}

function octahedronMesh(): TriangleMesh {
  const verts: Vec3[] = [
    [1, 0, 0],
    [-1, 0, 0],
    [0, 1, 0],
    [0, -1, 0],
    [0, 0, 1],
    [0, 0, -1],
  ];
  const faces = [
    [4, 0, 2],
    [4, 2, 1],
    [4, 1, 3],
    [4, 3, 0],
    [5, 2, 0],
    [5, 1, 2],
    [5, 3, 1],
    [5, 0, 3],
  ];
  return normalizeMesh(subdivideFlatWatertight(convexPolyhedron(verts, faces, "Octahedron")));
}

function icosahedronVertices(): Vec3[] {
  const phi = (1 + Math.sqrt(5)) * 0.5;
  return [
    [-1, phi, 0],
    [1, phi, 0],
    [-1, -phi, 0],
    [1, -phi, 0],
    [0, -1, phi],
    [0, 1, phi],
    [0, -1, -phi],
    [0, 1, -phi],
    [phi, 0, -1],
    [phi, 0, 1],
    [-phi, 0, -1],
    [-phi, 0, 1],
  ];
}

function icosahedronFaces(): number[][] {
  return [
    [0, 11, 5],
    [0, 5, 1],
    [0, 1, 7],
    [0, 7, 10],
    [0, 10, 11],
    [1, 5, 9],
    [5, 11, 4],
    [11, 10, 2],
    [10, 7, 6],
    [7, 1, 8],
    [3, 9, 4],
    [3, 4, 2],
    [3, 2, 6],
    [3, 6, 8],
    [3, 8, 9],
    [4, 9, 5],
    [2, 4, 11],
    [6, 2, 10],
    [8, 6, 7],
    [9, 8, 1],
  ];
}

function icosahedronMesh(): TriangleMesh {
  return normalizeMesh(convexPolyhedron(icosahedronVertices(), icosahedronFaces(), "Icosahedron"));
}

function dodecahedronMesh(): TriangleMesh {
  const icoVerts = icosahedronVertices();
  const icoFaces = icosahedronFaces();
  const verts: Vec3[] = icoFaces.map(([a, b, c]) => [
    (icoVerts[a][0] + icoVerts[b][0] + icoVerts[c][0]) / 3,
    (icoVerts[a][1] + icoVerts[b][1] + icoVerts[c][1]) / 3,
    (icoVerts[a][2] + icoVerts[b][2] + icoVerts[c][2]) / 3,
  ]);
  const faces: number[][] = [];
  for (let vIdx = 0; vIdx < icoVerts.length; vIdx++) {
    const incident: number[] = [];
    for (let fIdx = 0; fIdx < icoFaces.length; fIdx++) {
      if (icoFaces[fIdx].includes(vIdx)) incident.push(fIdx);
    }
    const raw = icoVerts[vIdx];
    const len = Math.hypot(raw[0], raw[1], raw[2]) || 1;
    const nx = raw[0] / len;
    const ny = raw[1] / len;
    const nz = raw[2] / len;
    const ref: Vec3 = Math.abs(nz) < 0.9 ? [0, 0, 1] : [1, 0, 0];
    let ux = ref[1] * nz - ref[2] * ny;
    let uy = ref[2] * nx - ref[0] * nz;
    let uz = ref[0] * ny - ref[1] * nx;
    const uLen = Math.hypot(ux, uy, uz) || 1;
    ux /= uLen;
    uy /= uLen;
    uz /= uLen;
    const vx = ny * uz - nz * uy;
    const vy = nz * ux - nx * uz;
    const vz = nx * uy - ny * ux;

    incident.sort((a, b) => {
      const pa = verts[a];
      const pb = verts[b];
      const aa = Math.atan2(pa[0] * vx + pa[1] * vy + pa[2] * vz, pa[0] * ux + pa[1] * uy + pa[2] * uz);
      const ab = Math.atan2(pb[0] * vx + pb[1] * vy + pb[2] * vz, pb[0] * ux + pb[1] * uy + pb[2] * uz);
      return aa - ab;
    });
    faces.push(incident);
  }
  return normalizeMesh(convexPolyhedron(verts, faces, "Dodecahedron"));
}

/** Razor-sharp z = 0 ground reticle ring anchor matching ShapeLibrary.stereoDepthReticle. */
export function buildStereoDepthReticleMesh(
  samples = 96,
  innerRadius = 0.935,
  outerRadius = 1.0,
  halfDepth = 0.002,
): TriangleMesh {
  const outer: Vec2[] = [];
  const inner: Vec2[] = [];
  for (let i = 0; i < samples; i++) {
    const a = (i / samples) * Math.PI * 2;
    outer.push([outerRadius * Math.cos(a), outerRadius * Math.sin(a)]);
    inner.push([innerRadius * Math.cos(a), innerRadius * Math.sin(a)]);
  }
  const parts: TriangleMesh[] = [extrudeAnnulus(outer, inner, halfDepth, "Reticle Ring")];
  const tickLen = 0.12;
  const tickHalfW = 0.022;
  const tickInner = innerRadius - tickLen;
  const tickOuter = innerRadius + 0.015;
  for (let k = 0; k < 4; k++) {
    const angle = (k * Math.PI) / 2;
    const c = Math.cos(angle);
    const s = Math.sin(angle);
    const nx = -s * tickHalfW;
    const ny = c * tickHalfW;
    parts.push(
      extrudePolygon(
        [
          [c * tickInner - nx, s * tickInner - ny],
          [c * tickOuter - nx, s * tickOuter - ny],
          [c * tickOuter + nx, s * tickOuter + ny],
          [c * tickInner + nx, s * tickInner + ny],
        ],
        halfDepth,
        `Tick ${k}`,
      ),
    );
  }
  return appendMeshParts("Stereo Depth Reticle", parts);
}

/** Watertight subdivided quad-strip matching ShapeLibrary.calibrationArcSegment. */
export function buildCalibrationArcSegmentMesh(
  halfWidth = 1.0,
  halfHeight = 0.04,
  halfDepth = 0.04,
  segments = 12,
): TriangleMesh {
  const n = Math.max(2, segments);
  const stride = n + 1;
  const pos: number[] = [];
  const xs: number[] = [];
  for (let i = 0; i <= n; i++) xs.push(-halfWidth + (2 * halfWidth * i) / n);
  for (const x of xs) pos.push(x, -halfHeight, halfDepth);
  for (const x of xs) pos.push(x, halfHeight, halfDepth);
  for (const x of xs) pos.push(x, -halfHeight, -halfDepth);
  for (const x of xs) pos.push(x, halfHeight, -halfDepth);

  const fb = 0;
  const ft = stride;
  const bb = 2 * stride;
  const bt = 3 * stride;
  const idx: number[] = [];
  for (let i = 0; i < n; i++) {
    const j = i + 1;
    idx.push(fb + i, fb + j, ft + j, fb + i, ft + j, ft + i);
    idx.push(bb + i, bt + j, bb + j, bb + i, bt + i, bt + j);
    idx.push(ft + i, ft + j, bt + j, ft + i, bt + j, bt + i);
    idx.push(bb + i, bb + j, fb + j, bb + i, fb + j, fb + i);
  }
  idx.push(bb, fb, ft, bb, ft, bt);
  idx.push(fb + n, bb + n, bt + n, fb + n, bt + n, ft + n);
  return {
    name: "Calibration Arc Segment",
    positions: Float32Array.from(pos),
    indices: Uint32Array.from(idx),
  };
}

const EXTENDED_SHAPE_CACHE = new Map<ExtendedShapeId, TriangleMesh>();

/** Build any of the 13 macOS parametric 3D shapes (+ cubeCrystal) as a normalized TriangleMesh. */
export function buildExtendedShapeMesh(id: ExtendedShapeId): TriangleMesh {
  const cached = EXTENDED_SHAPE_CACHE.get(id);
  if (cached) return cached;

  let mesh: TriangleMesh;
  switch (id) {
    case "lightningBolt":
      mesh = lightningBoltMesh();
      break;
    case "sealRing":
      mesh = scallopedSealRingMesh();
      break;
    case "tetrahedron":
      mesh = tetrahedronMesh();
      break;
    case "cube":
      mesh = cubeMesh();
      break;
    case "octahedron":
      mesh = octahedronMesh();
      break;
    case "dodecahedron":
      mesh = dodecahedronMesh();
      break;
    case "icosahedron":
      mesh = icosahedronMesh();
      break;
    case "star":
    case "crystal":
    case "torus":
    case "heart":
    case "crescent":
    case "saturn":
    case "cubeCrystal":
      mesh = getBuiltInShapeMesh(id);
      break;
  }
  EXTENDED_SHAPE_CACHE.set(id, mesh);
  return mesh;
}

/** Lenient shape name lookup matching ParametricShape.named(_:). */
export function lookupExtendedShapeByName(raw: string): ExtendedShapeId | null {
  const key = raw.toLowerCase().replace(/[^a-z]/g, "");
  for (const s of EXTENDED_SHAPES) {
    if (s.id.toLowerCase() === key || s.label.toLowerCase().replace(/[^a-z]/g, "") === key) {
      return s.id;
    }
  }
  const aliases: Array<[string, ExtendedShapeId]> = [
    ["bolt", "lightningBolt"],
    ["lightning", "lightningBolt"],
    ["moon", "crescent"],
    ["planet", "saturn"],
    ["saturn", "saturn"],
    ["ring", "sealRing"],
    ["seal", "sealRing"],
    ["badge", "sealRing"],
    ["gem", "crystal"],
    ["diamond", "crystal"],
    ["crystal", "crystal"],
    ["donut", "torus"],
    ["torus", "torus"],
    ["heart", "heart"],
    ["star", "star"],
    ["tetra", "tetrahedron"],
    ["pyramid", "tetrahedron"],
    ["box", "cube"],
    ["hexahedron", "cube"],
    ["cube", "cube"],
    ["octa", "octahedron"],
    ["dodeca", "dodecahedron"],
    ["icosa", "icosahedron"],
  ];
  for (const [alias, id] of aliases) {
    if (key.includes(alias)) return id;
  }
  return null;
}

/** Create a StudioLayer for any ExtendedShapeId (attaching customMesh for shapes beyond base ShapeId). */
export function createExtendedShapeLayer(
  shape: ExtendedShapeId,
  overrides: Partial<StudioLayer> = {},
): StudioLayer {
  const meta = EXTENDED_SHAPES.find((s) => s.id === shape);
  const isBase: boolean =
    shape === "star" ||
    shape === "crystal" ||
    shape === "torus" ||
    shape === "heart" ||
    shape === "crescent" ||
    shape === "saturn" ||
    shape === "cubeCrystal" ||
    shape === "sealRing";
  const baseId: ShapeId = isBase ? (shape as ShapeId) : "crystal";
  const layer = createShapeLayer(baseId, {
    name: meta?.label ?? shape,
    ...overrides,
  });
  if (!layer.customMesh && (!isBase || shape === "sealRing")) {
    layer.customMesh = buildExtendedShapeMesh(shape);
  }
  return layer;
}

// ============================================================================
// 2. Curated 9 macOS Starter Templates (1:1 parity with DiscEditing.swift)
// ============================================================================

export type MacosTemplateId =
  | "moonlitCat"
  | "cyberValkyrie"
  | "celestialDragon"
  | "twinKoi"
  | "animatedTiltEmblem"
  | "merkabaMandala"
  | "metatronCube"
  | "celestialMandala"
  | "rotating3DDepth"
  | "trueStereoV2"
  | "cdRWCalibrationSpoke";

export interface MacosStarterTemplate {
  id: MacosTemplateId;
  title: string;
  subtitle: string;
  symbol: string;
  defaultAnimation?: AnimationConfig;
  createDocument: (title?: string) => StudioDocument;
}

export function baseStudioDocument(overrides: Partial<StudioDocument> = {}): StudioDocument {
  return {
    title: "HOLODISC",
    format: "bdr",
    mediaPreset: "cmcmagBA5",
    renderStyle: "stereoParallax3D",
    stereoViewPreset: "continuousFullBand8",
    views: 16,
    lightElevationDeg: 35,
    lightAzimuthDeg: 225,
    spiralShearTrimDeg: -3,
    span: "full",
    layers: [],
    ...overrides,
  };
}

/** Same dimensions as DiscProject.calibrationSpokes on macOS. Take settings only:
 * the test disc must never inherit the current design, its animation or tile wall.
 */
export function createCalibrationDocument(
  { format, mediaPreset, spiralShearTrimDeg }: Pick<StudioDocument, "format" | "mediaPreset" | "spiralShearTrimDeg">,
): StudioDocument {
  if (format === "cdr700") return { ...createCdCalibrationDocument(), spiralShearTrimDeg };

  function part(
    name: string, mesh: TriangleMesh, radiusMm: number, angleDeg: number,
    scale: number, carrierPeriodUm: number, curved = false,
  ) {
    return createExtendedShapeLayer("cube", {
      name, customMesh: mesh, objText: meshToObjText(mesh),
      radiusMm, angleDeg, scale, carrierPeriodUm,
      yaw3DDeg: 0, pitch3DDeg: 0, depthScale: 0.4,
      curveAroundDisc: curved, curveStrength: curved ? 1 : 0,
      repeatCount: 12, symmetryMode: "radial",
    });
  }
  return baseStudioDocument({
    title: "CALIBRATION", format,
    mediaPreset: format === "dvdr" ? "dvdR47" : mediaPreset,
    spiralShearTrimDeg, smartTrimOuterBlank: false,
    renderStyle: "crispHologram", views: 1, span: "quickRing",
    layers: [
      part("Clock Spokes (12×)", boxMesh(0.045, 1, 0.04, "Spoke"), 41, 0, 15, 1.19),
      part("±15° Reference Ticks", boxMesh(0.14, 1, 0.04, "Tick"), 53, 15, 3, 1.02),
      part("Inner Bounding Ring", buildCalibrationArcSegmentMesh(1, 0.08), 26, 15, 6.85, 0.90, true),
      part("Outer Bounding Ring", buildCalibrationArcSegmentMesh(1, 0.04), 56, 15, 14.70, 0.90, true),
    ],
  });
}

export function createCdCalibrationDocument(): StudioDocument {
  const spoke = boxMesh(0.06, 1, 0.04, CD_CALIBRATION_SPOKE);
  return baseStudioDocument({
    title: CD_CALIBRATION_SPOKE,
    format: "cdr700",
    mediaPreset: "cdR700",
    renderStyle: "crispHologram",
    views: 1,
    span: "halfDisc",
    spiralShearTrimDeg: 0,
    layers: [createExtendedShapeLayer("cube", {
      name: CD_CALIBRATION_SPOKE,
      customMesh: spoke,
      objText: meshToObjText(spoke),
      radiusMm: 40,
      angleDeg: 90,
      scale: 5,
      yaw3DDeg: 0,
      pitch3DDeg: 0,
      repeatCount: 12,
      symmetryMode: "radial",
    })],
  });
}

export { STARTER_CATALOG, lookupMacosTemplateByName } from "./starterCatalog";

// ============================================================================
// 3. Multiview Stereo Parallax, Sculpted 3D & Tilt Animation FISTA Solver
// ============================================================================

export type AnimationMode = "static3D" | "tiltFlipbook" | "turntable";
export type MotionPreset = "spin" | "pulse" | "orbit" | "wave" | "flip" | "turn3D";
export type IlluminantKind = "whiteFlashlight" | "phoneLED" | "narrowband532";
export type StereoPresetId = "continuousFullBand8" | "twoView" | "fourView" | "narrowband532";
export type StereoProjectionMode = "uprightTopArc" | "sectorUpright" | "tangential";

export interface ImportedFlipbookFrame {
  name: string;
  width: number;
  height: number;
  luma: Uint8Array;
  alpha: Uint8Array;
}

export interface AnimationConfig {
  mode: AnimationMode;
  preset: MotionPreset | null;
  frameCount: number;
  illuminant: IlluminantKind;
  stereoPreset?: StereoPresetId;
  stereoProjectionMode?: StereoProjectionMode;
  stereoSectorCount?: number;
  importedFrames?: ImportedFlipbookFrame[];
  flipbookLayerId?: string;
  flipbookName?: string;
}

export interface GratingCarrierSpec {
  id: string;
  label: string;
  periodT: number;
  periodTExact: number;
  periodUm: number;
  bytes: number[];
}

export interface FrameClarityReport {
  illuminant: IlluminantKind;
  frameCount: number;
  separation: number;
  separationPercent: number;
  brightness: number;
  isClean: boolean;
  badge: "Crisp" | "Clean" | "Soft" | "Ghosting";
  recommendedMaxFrames: number;
  cleanRange: [number, number];
}

export interface AnimationFrameField {
  frameIndex: number;
  radialBins: number;
  angularBins: number;
  brightness: Float32Array;
  depthMap: Float32Array;
  tintMap: Uint8Array;
  layerIndex: Uint8Array;
}

export interface SolvedTiltWeights {
  carriers: GratingCarrierSpec[];
  posesDeg: number[];
  responseMatrix: number[][];
  patternIndex: Uint16Array;
  patternWeights: Float32Array;
  patternCount: number;
  carrierCount: number;
  displayGain: number;
  clarity: FrameClarityReport;
}

/** Exact CHoloDiscFast cell-kind tags matching holodisc_fast.h. */
export const HD_CELL_DARK = 0;
export const HD_CELL_CONST_BYTE = 1;
export const HD_CELL_DITHER_SINGLE = 2;
export const HD_CELL_CONST_MULTI = 3;
export const HD_CELL_DITHER_MULTI = 4;
export const HD_CELL_ANIM = 5;

export interface OpticalLutPayload {
  parallax?: ParallaxReport;
  radialBins: number;
  angularBins: number;
  rMinMm: number;
  rMaxMm: number;
  filler: number;
  cellKind: Uint8Array;
  cellByte: Uint8Array;
  cellStep: Uint32Array;
  rowUniformByte: Int16Array;
  cellCarrierOffset: Uint32Array | null;
  cellCarrierLen: Uint16Array | null;
  carrierPool: Uint8Array | null;
  hasAnimation: boolean;
  animCarrierCount: number;
  animPatternCount: number;
  animPatternIndex: Uint16Array;
  animPatternWeights: Float32Array;
  animCarrierPeriodsUm: Float64Array;
  animCarrierOffsets: Uint32Array;
  animCarrierLens: Uint16Array;
  animCarrierPool: Uint8Array;
  useViterbiTrellis: boolean;
  stereoCosineWarp: boolean;
  stereoSectorCount: number;
  stereoSectorCenterRad: number;
  trellisDarkPeriodUm: number;
  trellisBlockGroup: number;
  stereoMaxBasePeriodUm: number;
  /** Optional center-view brightness grid matching `(radialBins × angularBins)` when re-projected at burnMaster resolution. */
  centerBrightness?: Float32Array;
}

const TILT_POSE_COUNT = 40;
const TILT_MIN_DEG = -25.0;
const TILT_MAX_DEG = 25.0;
const TILT_LAMP_OFFSET_DEG = 78.0;
const GRATING_BANDWIDTH_NM = 5.0;
const CLEAN_SEPARATION_THRESHOLD = 0.58;

export const FULL_BAND_STEREO_MAX_T = 15.2;
export const FULL_BAND_STEREO_MIN_T = 5.6;
export const FULL_BAND_STEREO_DARK_T = 4.45;
export const STRAIGHT_ON_STEREO_LONG_T = 13.4;
export const STRAIGHT_ON_STEREO_SHORT_T = 10.1;
export const STRAIGHT_ON_STEREO_DARK_T = 6.0;

/** Analytic CIE 1931 photopic luminosity V(λ) matching Wyman et al. multi-lobe fit. */
function cie1931Y(nm: number): number {
  const t1 = (nm - 568.8) * (nm < 568.8 ? 0.0213 : 0.0247);
  const t2 = (nm - 530.9) * (nm < 530.9 ? 0.0613 : 0.0322);
  return 0.821 * Math.exp(-0.5 * t1 * t1) + 0.286 * Math.exp(-0.5 * t2 * t2);
}

export function illuminantPower(illuminant: IlluminantKind, nm: number): number {
  const g = (mu: number, sigma: number) => Math.exp(-0.5 * ((nm - mu) / sigma) ** 2);
  switch (illuminant) {
    case "whiteFlashlight":
      return 0.4 + 0.6 * g(590, 150);
    case "phoneLED":
      return g(450, 10) + 0.8 * g(565, 45);
    case "narrowband532":
      return g(532, 2.5);
  }
}

export function illuminantCleanFrameRange(illuminant: IlluminantKind): [number, number] {
  switch (illuminant) {
    case "whiteFlashlight":
      return [2, 6];
    case "phoneLED":
      return [2, 8];
    case "narrowband532":
      return [2, 16];
  }
}

/** Verified ISO/IEC 30190 1-7PP BD-R grating codebook (4T…16T) matching GratingCodebook.bdr. */
export const BDR_GRATING_CODEBOOK: readonly GratingCarrierSpec[] = (() => {
  const motifs: Record<number, { id: string; label: string; bytes: number[]; periodUm?: number }> = {
    4: { id: "cb4t", label: "4T Dark", bytes: [0xaa] },
    5: { id: "cb5t", label: "5T UV", bytes: [0xaa] },
    6: { id: "cb6t", label: "6T Dark", bytes: [0xaa] },
    7: { id: "cb7t", label: "7T 3+4", bytes: [0x5a, 0x0d, 0x68, 0x35, 0xa0, 0xd6, 0x83] },
    8: { id: "cb8t", label: "0x16", bytes: [0x16] },
    9: { id: "cb9t", label: "9T 4+5", bytes: [0x6d, 0xb6, 0xdb] },
    10: { id: "cb10t", label: "10T 5+5", bytes: [0x46, 0xd1, 0xb4, 0x6d, 0x1b] },
    11: { id: "cb11t", label: "11T 5+5+6", bytes: [0x46, 0xed, 0x11, 0xb2] },
    12: { id: "cb12t", label: "0x11", bytes: [0x11] },
    13: { id: "cb13t", label: "13T 6+7+8", bytes: [0x0a, 0xc2, 0xb1, 0x11, 0x11] },
    14: { id: "cb14t", label: "14T 6+7+8", bytes: [0x0a, 0xc2, 0xb1, 0x11, 0x11], periodUm: 1.043 },
    15: { id: "cb15t", label: "15T 7+8", bytes: [0x0a, 0xc2, 0xb0, 0xac, 0x2b] },
    16: { id: "cb16t", label: "0x0B 0x72", bytes: [0x0b, 0x72], periodUm: 1.192 },
  };
  const out: GratingCarrierSpec[] = [];
  for (let t = 4; t <= 16; t++) {
    const m = motifs[t];
    out.push({
      id: m.id,
      label: m.label,
      periodT: t,
      periodTExact: t,
      periodUm: m.periodUm ?? (t * CHANNEL_BIT_LENGTH_NM) / 1000,
      bytes: m.bytes,
    });
  }
  return out;
})();

/** 9-step normal-mapped 1-7PP carrier ladder matching SculptedCarrierLadder.rungs. */
export const SCULPTED_CARRIER_LADDER: readonly GratingCarrierSpec[] = [
  BDR_GRATING_CODEBOOK[3], // 7T
  BDR_GRATING_CODEBOOK[4], // 8T
  BDR_GRATING_CODEBOOK[5], // 9T
  BDR_GRATING_CODEBOOK[6], // 10T
  BDR_GRATING_CODEBOOK[8], // 12T
  BDR_GRATING_CODEBOOK[9], // 13T
  { id: "sculpt14t", label: "14T 6+7+8", periodT: 14, periodTExact: 14, periodUm: 1.0731, bytes: [0x0a, 0xc2, 0xb1] },
  BDR_GRATING_CODEBOOK[11], // 15T
  BDR_GRATING_CODEBOOK[12], // 16T
];

/** Continuous-frequency 17PP Viterbi trellis codebook matching GratingCodebook.continuousTrellis. */
export function buildContinuousTrellisCodebook(
  count = 32,
  minT = 7.5,
  maxT = 16.0,
): GratingCarrierSpec[] {
  const n = Math.max(2, Math.min(64, Math.round(count)));
  const loT = Math.max(4.0, Math.min(minT, maxT));
  const hiT = Math.max(loT + 1e-6, maxT);
  const logLo = Math.log(loT);
  const logHi = Math.log(hiT);
  const out: GratingCarrierSpec[] = [];
  for (let i = 0; i < n; i++) {
    const frac = i / (n - 1);
    const periodTExact = Math.exp(logLo + (logHi - logLo) * frac);
    const periodUm = (periodTExact * CHANNEL_BIT_LENGTH_NM) / 1000;
    const nearestT = Math.max(4, Math.min(16, Math.round(periodTExact)));
    const fallback = BDR_GRATING_CODEBOOK[nearestT - 4]?.bytes ?? [0x11];
    out.push({
      id: `trellis-${String(i).padStart(2, "0")}`,
      label: `${periodTExact.toFixed(2)}T`,
      periodT: nearestT,
      periodTExact,
      periodUm,
      bytes: fallback,
    });
  }
  return out;
}

/** Direct 8-carrier full-band stereo codebook (15.20T … 5.60T) matching continuousFullBandStereo8. */
export const CONTINUOUS_FULL_BAND_STEREO8_CODEBOOK: readonly GratingCarrierSpec[] = (() => {
  const count = 8;
  const ratio = FULL_BAND_STEREO_MIN_T / FULL_BAND_STEREO_MAX_T;
  const out: GratingCarrierSpec[] = [];
  for (let k = 0; k < count; k++) {
    const periodT = FULL_BAND_STEREO_MAX_T * Math.pow(ratio, k / (count - 1));
    out.push({
      id: `fullband8-${k}-${periodT.toFixed(2)}T`,
      label: `${periodT.toFixed(2)}T`,
      periodT: Math.round(periodT),
      periodTExact: periodT,
      periodUm: (periodT * CHANNEL_BIT_LENGTH_NM) / 1000,
      bytes: [0x0a, 0xc2, 0xb1, 0x11, 0x11],
    });
  }
  return out;
})();

// Match GratingCodebook.continuousFullBandStereoResponse. This angle centers
// the two broadband eye responses. 40.5° is specific to the two-view carrier pair.
export const FULL_BAND_LAMP_ANGLE_DEG = 55.1;
export const FULL_BAND_VIEW_ANGLES_DEG = Array.from({ length: 8 }, (_, i) => -15.75 + 4.5 * i);

/** Relative contribution of each carrier at a physical eye position. Preview only. */
export function fullBandEyeResponse(eyeDeg: number, illuminant: IlluminantKind): number[] {
  const delta = Math.sin(FULL_BAND_LAMP_ANGLE_DEG * Math.PI / 180) + Math.sin(eyeDeg * Math.PI / 180);
  const weights = CONTINUOUS_FULL_BAND_STEREO8_CODEBOOK.map(({ periodUm }) => {
    const center = 1000 * periodUm * delta;
    const sigma = Math.max(5, center * 0.042 / 2.355);
    let sum = 0;
    for (let nm = 400; nm <= 700; nm += 2) {
      const d = (nm - center) / sigma;
      if (Math.abs(d) < 4.5) sum += illuminantPower(illuminant, nm) * cie1931Y(nm) * Math.exp(-0.5 * d * d);
    }
    return sum;
  });
  const total = weights.reduce((sum, w) => sum + w, 0);
  return total > 0 ? weights.map(w => w / total) : weights;
}

/** Direct 2-carrier straight-on stereo codebook (13.40T / 10.10T) matching straightOnStereoPair. */
export const STRAIGHT_ON_STEREO_PAIR_CODEBOOK: readonly GratingCarrierSpec[] = [
  {
    id: "stereo-right-13.40T",
    label: "13.40T",
    periodT: 13,
    periodTExact: STRAIGHT_ON_STEREO_LONG_T,
    periodUm: (STRAIGHT_ON_STEREO_LONG_T * CHANNEL_BIT_LENGTH_NM) / 1000,
    bytes: [0x0a, 0xc2, 0xb1, 0x11, 0x11],
  },
  {
    id: "stereo-left-10.10T",
    label: "10.10T",
    periodT: 10,
    periodTExact: STRAIGHT_ON_STEREO_SHORT_T,
    periodUm: (STRAIGHT_ON_STEREO_SHORT_T * CHANNEL_BIT_LENGTH_NM) / 1000,
    bytes: [0x46, 0xd1, 0xb4, 0x6d, 0x1b],
  },
];

const FULL_BAND_8_TINT_PROFILES: Record<SpectralTint, readonly number[]> = {
  neutral: [0.125, 0.125, 0.125, 0.125, 0.125, 0.125, 0.125, 0.125],
  crimson: [0.42, 0.3, 0.16, 0.08, 0.04, 0.0, 0.0, 0.0],
  warmGold: [0.22, 0.22, 0.18, 0.16, 0.12, 0.06, 0.02, 0.02],
  emerald: [0.06, 0.14, 0.24, 0.24, 0.18, 0.1, 0.04, 0.0],
  electricBlue: [0.02, 0.06, 0.14, 0.24, 0.26, 0.18, 0.08, 0.02],
  prismSolar: [0.3, 0.0, 0.28, 0.0, 0.24, 0.0, 0.18, 0.0],
  prismNebula: [0.0, 0.18, 0.0, 0.26, 0.0, 0.3, 0.0, 0.26],
  // Exact macOS DiscComposition.swift:145 tri-band spectrum weights
  prismSpectrum: [0.35, 0.04, 0.0, 0.31, 0.04, 0.0, 0.22, 0.04],
  // Dynamic per-view motion boost handled in quantization loop (matching MultiviewProjector.swift:1166-1167)
  prismMotion: [0.42, 0.42, 0.42, 0.42, 0.42, 0.42, 0.42, 0.42],
};

const TINT_CODE_TO_NAME: readonly SpectralTint[] = [
  "neutral",
  "warmGold",
  "crimson",
  "emerald",
  "electricBlue",
  "prismSolar",
  "prismNebula",
  "prismSpectrum",
  "prismMotion",
];

interface InternalTiltModel {
  illuminant: IlluminantKind;
  posesDeg: number[];
  periodsUm: number[];
  matrix: number[][];
  sigma: number;
  activeLo: number;
  activeHi: number;
  rowWeights: number[];
}

function buildTiltResponseModel(
  illuminant: IlluminantKind,
  carriers: readonly GratingCarrierSpec[],
  poses = TILT_POSE_COUNT,
): InternalTiltModel {
  const posesDeg: number[] = [];
  for (let i = 0; i < poses; i++) {
    posesDeg.push(TILT_MIN_DEG + ((TILT_MAX_DEG - TILT_MIN_DEG) * i) / Math.max(1, poses - 1));
  }
  const periodsUm = carriers.map((c) => c.periodUm);
  const lambdas: number[] = [];
  const weights: number[] = [];
  for (let l = 400; l <= 700; l += 2) {
    lambdas.push(l);
    weights.push(illuminantPower(illuminant, l) * cie1931Y(l));
  }
  const alpha = (TILT_LAMP_OFFSET_DEG * Math.PI) / 180;
  let peak = 0;
  const matrix: number[][] = posesDeg.map((tau) => {
    const t = (tau * Math.PI) / 180;
    const geom = Math.sin(alpha + t) + Math.sin(t);
    return periodsUm.map((period) => {
      const center = period * 1000 * geom;
      let sum = 0;
      for (let i = 0; i < lambdas.length; i++) {
        const d = (lambdas[i] - center) / GRATING_BANDWIDTH_NM;
        if (Math.abs(d) < 5) sum += weights[i] * Math.exp(-0.5 * d * d);
      }
      if (sum > peak) peak = sum;
      return sum;
    });
  });
  if (peak > 0) {
    for (let r = 0; r < matrix.length; r++) {
      for (let c = 0; c < matrix[r].length; c++) matrix[r][c] /= peak;
    }
  }

  // Column RMS widths for Zwicker sigma
  const widths: number[] = [];
  for (let j = 0; j < periodsUm.length; j++) {
    let total = 0;
    for (let i = 0; i < poses; i++) total += matrix[i][j];
    if (total <= 1e-9) {
      widths.push(poses);
      continue;
    }
    let mean = 0;
    for (let i = 0; i < poses; i++) mean += i * matrix[i][j];
    mean /= total;
    let variance = 0;
    for (let i = 0; i < poses; i++) variance += (i - mean) ** 2 * matrix[i][j];
    widths.push(Math.sqrt(variance / total));
  }
  widths.sort((a, b) => a - b);
  const medianWidth = widths.length > 0 ? widths[Math.floor(widths.length / 2)] : 1;
  const sigma = Math.max(0.5, 0.5 * medianWidth);

  let activeLo = 0;
  let activeHi = Math.max(0, poses - 1);
  if (illuminant === "whiteFlashlight" || illuminant === "phoneLED") {
    const loIdx = posesDeg.findIndex((p) => p >= -22.5);
    activeLo = loIdx >= 0 ? loIdx : 0;
    let hiIdx = activeLo;
    for (let i = poses - 1; i >= activeLo; i--) {
      if (posesDeg[i] <= 9.8) {
        hiIdx = i;
        break;
      }
    }
    activeHi = Math.max(activeLo, hiIdx);
  }

  let rowWeights: number[];
  if (illuminant === "whiteFlashlight" || illuminant === "phoneLED") {
    const raw = posesDeg.map((tau) => {
      const t = (tau * Math.PI) / 180;
      const g = Math.max(1e-6, Math.sin(alpha + t) + Math.sin(t));
      const gp = Math.max(1e-6, Math.cos(alpha + t) + Math.cos(t));
      return Math.sqrt(gp / g);
    });
    let sum = 0;
    const count = Math.max(1, activeHi - activeLo + 1);
    for (let i = activeLo; i <= activeHi; i++) sum += raw[i];
    const mean = sum / count;
    rowWeights = raw.map((v) => v / Math.max(1e-9, mean));
  } else {
    rowWeights = new Array<number>(poses).fill(1.0);
  }

  return { illuminant, posesDeg, periodsUm, matrix, sigma, activeLo, activeHi, rowWeights };
}

function logGratingGeometry(tauDeg: number): number {
  const alpha = (TILT_LAMP_OFFSET_DEG * Math.PI) / 180;
  const t = (tauDeg * Math.PI) / 180;
  return Math.log(Math.max(1e-6, Math.sin(alpha + t) + Math.sin(t)));
}

function activeFrameOfPose(model: InternalTiltModel, poseIdx: number, frames: number): number | null {
  if (poseIdx < model.activeLo || poseIdx > model.activeHi) return null;
  const k = Math.max(1, frames);
  if (model.illuminant === "whiteFlashlight" || model.illuminant === "phoneLED") {
    const uLo = logGratingGeometry(model.posesDeg[model.activeLo]);
    const uHi = logGratingGeometry(model.posesDeg[model.activeHi]);
    const u = logGratingGeometry(model.posesDeg[poseIdx]);
    const frac = (u - uLo) / Math.max(1e-9, uHi - uLo);
    if (k === 2) {
      if (frac < 0.35) return 0;
      if (frac >= 0.65) return 1;
      return null;
    }
    return Math.min(k - 1, Math.max(0, Math.floor(frac * k)));
  }
  const span = Math.max(1, model.activeHi - model.activeLo + 1);
  return Math.min(k - 1, Math.floor(((poseIdx - model.activeLo) * k) / span));
}

function zwickerFilterApply(y: readonly number[], sigma: number): number[] {
  const radius = Math.max(1, Math.ceil(3 * sigma));
  const kernel: number[] = [];
  let sumK = 0;
  for (let o = -radius; o <= radius; o++) {
    const v = Math.exp(-0.5 * (o / sigma) ** 2);
    kernel.push(v);
    sumK += v;
  }
  for (let i = 0; i < kernel.length; i++) kernel[i] /= sumK;

  return y.map((_, i) => {
    let acc = 0;
    let norm = 0;
    for (let o = 0; o < kernel.length; o++) {
      const j = i + o - radius;
      if (j < 0 || j >= y.length) continue;
      acc += kernel[o] * y[j];
      norm += kernel[o];
    }
    return norm > 0 ? acc / norm : 0;
  });
}

/** Euclidean projection onto the capped simplex {w >= 0, sum(w) <= 1}. */
export function projectCappedSimplex(v: readonly number[]): number[] {
  const clipped = v.map((x) => Math.max(0, x));
  let sum = 0;
  for (const x of clipped) sum += x;
  if (sum <= 1) return clipped;
  const u = [...v].sort((a, b) => b - a);
  let css = 0;
  let theta = 0;
  for (let j = 0; j < u.length; j++) {
    css += u[j];
    const t = (css - 1) / (j + 1);
    if (u[j] - t > 0) theta = t;
  }
  return v.map((x) => Math.max(0, x - theta));
}

/** FISTA non-negative capped-simplex least squares: min ||A w - y||^2 s.t. w >= 0, sum(w) <= 1. */
export function fistaSimplexSolve(
  A: readonly (readonly number[])[],
  y: readonly number[],
  iterations = 240,
): number[] {
  const m = A.length;
  const n = m > 0 ? A[0].length : 0;
  if (m === 0 || n === 0) return [];

  const mul = (w: readonly number[]): number[] => {
    const out = new Array<number>(m);
    for (let i = 0; i < m; i++) {
      let s = 0;
      const row = A[i];
      for (let j = 0; j < n; j++) s += row[j] * w[j];
      out[i] = s;
    }
    return out;
  };
  const mulT = (r: readonly number[]): number[] => {
    const out = new Array<number>(n).fill(0);
    for (let i = 0; i < m; i++) {
      const ri = r[i];
      const row = A[i];
      for (let j = 0; j < n; j++) out[j] += row[j] * ri;
    }
    return out;
  };

  // Power iteration for Lipschitz constant ||A^T A||_2
  let v = new Array<number>(n).fill(1 / Math.sqrt(n));
  let lipschitz = 1.0;
  for (let it = 0; it < 35; it++) {
    const next = mulT(mul(v));
    let normSq = 0;
    for (let j = 0; j < n; j++) normSq += next[j] * next[j];
    const norm = Math.sqrt(normSq);
    if (norm <= 1e-12) break;
    lipschitz = norm;
    v = next.map((x) => x / norm);
  }

  const step = 1 / Math.max(lipschitz, 1e-9);
  let w = new Array<number>(n).fill(0);
  let z = [...w];
  let t = 1.0;

  for (let it = 0; it < iterations; it++) {
    const az = mul(z);
    const residual = new Array<number>(m);
    for (let i = 0; i < m; i++) residual[i] = az[i] - y[i];
    const grad = mulT(residual);
    const cand = new Array<number>(n);
    for (let j = 0; j < n; j++) cand[j] = z[j] - step * grad[j];
    const next = projectCappedSimplex(cand);
    const tNext = (1 + Math.sqrt(1 + 4 * t * t)) * 0.5;
    const mom = (t - 1) / tNext;
    const zNext = new Array<number>(n);
    for (let j = 0; j < n; j++) zNext[j] = next[j] + mom * (next[j] - w[j]);
    w = next;
    z = zNext;
    t = tNext;
  }
  return w;
}

function solveWeightedIntensities(
  model: InternalTiltModel,
  intensities: readonly number[],
  iterations = 220,
): number[] {
  if (!intensities.some((v) => v > 1e-6)) {
    return new Array<number>(model.periodsUm.length).fill(0);
  }
  const frames = Math.max(1, intensities.length);
  const raw = model.posesDeg.map((_, i) => {
    const f = activeFrameOfPose(model, i, frames);
    return f === null ? 0 : intensities[f];
  });
  const target = zwickerFilterApply(raw, model.sigma);
  if (model.illuminant === "whiteFlashlight" || model.illuminant === "phoneLED") {
    const weightedA = model.matrix.map((row, i) => {
      const s = model.rowWeights[i];
      return row.map((v) => v * s);
    });
    const weightedY = target.map((v, i) => v * model.rowWeights[i]);
    return fistaSimplexSolve(weightedA, weightedY, iterations);
  }
  return fistaSimplexSolve(model.matrix, target, iterations);
}

const CLARITY_MODEL_CACHE = new Map<IlluminantKind, InternalTiltModel>();
const MAX_CLEAN_CACHE = new Map<IlluminantKind, number>();

function getClarityModel(illuminant: IlluminantKind): InternalTiltModel {
  let m = CLARITY_MODEL_CACHE.get(illuminant);
  if (!m) {
    m = buildTiltResponseModel(illuminant, BDR_GRATING_CODEBOOK);
    CLARITY_MODEL_CACHE.set(illuminant, m);
  }
  return m;
}

function evaluateSeparation(model: InternalTiltModel, kRaw: number): { separation: number; brightness: number } {
  const frames = Math.max(2, Math.min(16, Math.round(kRaw)));
  let contrast = 0;
  let bright = 0;
  for (let f = 0; f < frames; f++) {
    const intensities = new Array<number>(frames).fill(0);
    intensities[f] = 1;
    const w = solveWeightedIntensities(model, intensities, 240);
    const sums = new Array<number>(frames).fill(0);
    const counts = new Array<number>(frames).fill(0);
    for (let i = 0; i < model.matrix.length; i++) {
      const g = activeFrameOfPose(model, i, frames);
      if (g === null) continue;
      let val = 0;
      for (let j = 0; j < w.length; j++) val += model.matrix[i][j] * w[j];
      sums[g] += val;
      counts[g] += 1;
    }
    const means = sums.map((s, idx) => (counts[idx] > 0 ? s / counts[idx] : 0));
    const inside = means[f];
    let leak = 0;
    for (let g = 0; g < frames; g++) {
      if (g !== f && means[g] > leak) leak = means[g];
    }
    contrast += Math.min(1, Math.max(0, (inside - leak) / (inside + leak + 1e-9)));
    bright += inside;
  }
  return { separation: contrast / frames, brightness: bright / frames };
}

/**
 * Compute optical tilt-frame separation clarity (%) and recommended maximum clean frames
 * for an illuminant (matching TiltAnimationSolver.separation & maxCleanFrames).
 */
export function computeFrameClarity(
  frameCount: number,
  illuminant: IlluminantKind,
): FrameClarityReport {
  const k = Math.max(2, Math.min(16, Math.round(frameCount)));
  const model = getClarityModel(illuminant);
  const { separation, brightness } = evaluateSeparation(model, k);

  let recommendedMaxFrames = MAX_CLEAN_CACHE.get(illuminant);
  if (recommendedMaxFrames === undefined) {
    let best = 2;
    for (let cand = 2; cand <= 16; cand++) {
      const { separation: sep } = evaluateSeparation(model, cand);
      if (sep < CLEAN_SEPARATION_THRESHOLD) break;
      best = cand;
    }
    recommendedMaxFrames = best;
    MAX_CLEAN_CACHE.set(illuminant, best);
  }

  let badge: FrameClarityReport["badge"];
  if (separation >= 0.75) badge = "Crisp";
  else if (separation >= CLEAN_SEPARATION_THRESHOLD) badge = "Clean";
  else if (separation >= 0.35) badge = "Soft";
  else badge = "Ghosting";

  return {
    illuminant,
    frameCount: k,
    separation,
    separationPercent: Math.round(separation * 100),
    brightness,
    isClean: separation >= CLEAN_SEPARATION_THRESHOLD,
    badge,
    recommendedMaxFrames,
    cleanRange: illuminantCleanFrameRange(illuminant),
  };
}

/** Clamp frame count to [2, recommendedMaxFrames] for clean white-light/LED separation. */
export function autoClampFrameCount(frameCount: number, illuminant: IlluminantKind): number {
  const clarity = computeFrameClarity(frameCount, illuminant);
  return Math.max(2, Math.min(clarity.recommendedMaxFrames, Math.round(frameCount)));
}

function normalizeAngleDeg(deg: number): number {
  const m = deg % 360;
  return m < 0 ? m + 360 : m;
}

/**
 * Number of animation frames (2..16) `generateAnimationFrames` builds: the imported flipbook length when frames
 * are imported, otherwise `animConfig.frameCount`.
 */
export function animationFrameCount(animConfig: AnimationConfig): number {
  const imported = animConfig.importedFrames ?? [];
  const rawK = imported.length > 0 ? imported.length : animConfig.frameCount;
  return Math.max(2, Math.min(16, Math.round(rawK)));
}

/**
 * Straight-on document the encoder etches for animation frame `f` (0-based, of `animationFrameCount`): the
 * imported flipbook frame swapped into the flipbook layer, or the MotionPreset transform at t = f / k, as a
 * single-view doc with stereo parallax rendered as sculpted 3D (AnimationComposer.frameProjects in
 * TiltAnimationSolver.swift). `generateAnimationFrames` composes exactly this document for every frame, and the
 * live Motion frame preview (`composeStudioFramePreviewField`) shows it.
 */
export function animationFrameDocument(
  doc: StudioDocument,
  animConfig: AnimationConfig,
  f: number,
): StudioDocument {
  const imported = animConfig.importedFrames ?? [];
  const k = animationFrameCount(animConfig);
  const t = f / k;
  const frameLayers: StudioLayer[] = doc.layers.map((layer, idx) => {
    const clone: StudioLayer = { ...layer };

    if (imported.length > 0) {
      const matchesFlipbook = layer.kind === "design2D" &&
        (!animConfig.flipbookLayerId || layer.id === animConfig.flipbookLayerId);
      if (matchesFlipbook) {
        const src = imported[f % imported.length];
        clone.kind = "design2D";
        clone.imageWidth = src.width;
        clone.imageHeight = src.height;
        clone.imageLuma = src.luma;
        clone.imageAlpha = src.alpha;
      }
      return clone;
    }

    if (!animConfig.preset || layer.kind === "curvedText3D") {
      return clone;
    }

    const phase = idx * 0.9;
    switch (animConfig.preset) {
      case "spin":
        clone.rotationDeg += 360 * t;
        break;
      case "pulse":
        if (clone.fillMode === "cover") {
          clone.coverZoom *= 1 + 0.25 * Math.sin(2 * Math.PI * t);
        } else {
          clone.scale *= 1 + 0.35 * Math.sin(2 * Math.PI * t);
        }
        break;
      case "orbit":
        if (clone.fillMode === "cover") {
          clone.rotationDeg += 360 * t;
        } else {
          clone.angleDeg = normalizeAngleDeg(clone.angleDeg + 360 * t);
        }
        break;
      case "wave":
        if (clone.fillMode === "ring") {
          clone.radiusMm = Math.min(56, Math.max(26, clone.radiusMm + 4 * Math.sin(2 * Math.PI * t + phase)));
        }
        break;
      case "flip":
        clone.rotationDeg += 180 * t;
        clone.depthScale *= Math.max(0.15, Math.abs(Math.cos(Math.PI * t)));
        break;
      case "turn3D":
        if (!clone.curveAroundDisc) {
          if (animConfig.mode === "turntable") {
            clone.yaw3DDeg += 360 * t;
          } else {
            const centered = k > 1 ? f / (k - 1) - 0.5 : 0;
            clone.yaw3DDeg += 72 * centered;
          }
        }
        break;
    }
    return clone;
  });

  return {
    ...doc,
    views: 1,
    renderStyle: doc.renderStyle === "stereoParallax3D" ? "sculpted3D" : doc.renderStyle,
    layers: frameLayers,
  };
}

/**
 * Generate 2..16 polar brightness/depth frames for procedural MotionPresets or imported flipbooks,
 * matching AnimationComposer.frameProjects in TiltAnimationSolver.swift.
 */
export function generateAnimationFrames(
  doc: StudioDocument,
  animConfig: AnimationConfig,
  options: { radialBins?: number; angularBins?: number } = {},
): AnimationFrameField[] {
  const k = animationFrameCount(animConfig);
  const radialBins = options.radialBins ?? 96;
  const angularBins = options.angularBins ?? 384;
  const frames: AnimationFrameField[] = [];

  for (let f = 0; f < k; f++) {
    const frameDoc = animationFrameDocument(doc, animConfig, f);
    const field = composeStudioField(frameDoc, { radialBins, angularBins });
    const layerIndex = new Uint8Array(field.field.length).fill(255);
    for (let c = 0; c < field.field.length; c++) {
      if (field.field[c] > 0.03) layerIndex[c] = 0;
    }
    frames.push({
      frameIndex: f,
      radialBins: field.radialBins,
      angularBins: field.angularBins,
      brightness: field.field,
      depthMap: field.depthMap,
      tintMap: field.tintMap,
      layerIndex,
    });
  }

  return frames;
}

/**
 * Solve multi-carrier FISTA non-negative grating weights across K animation frames
 * (matching AnimationComposer.composeTilt in TiltAnimationSolver.swift).
 */
export function solveTiltAnimationWeights(
  frames: readonly AnimationFrameField[],
  carriers: readonly GratingCarrierSpec[] = BDR_GRATING_CODEBOOK,
  illuminant: IlluminantKind = "whiteFlashlight",
  iterations = 200,
): SolvedTiltWeights {
  const k = Math.min(16, frames.length);
  const activeCarriers = carriers.length > 0 ? carriers : BDR_GRATING_CODEBOOK;
  const totalCells = k > 0 ? frames[0].brightness.length : 0;
  const model = buildTiltResponseModel(illuminant, activeCarriers);

  const quantModes: Array<{ thresholds: number[]; levels: number[] }> = [
    { thresholds: [0.05, 0.38, 0.68], levels: [0.0, 0.35, 0.7, 1.0] },
    { thresholds: [0.05, 0.5], levels: [0.0, 0.55, 1.0, 1.0] },
    { thresholds: [0.12], levels: [0.0, 1.0, 1.0, 1.0] },
  ];

  let uniqueKeys: number[] = [0];
  let patternIndex = new Uint16Array(totalCells);
  let chosenLevels = quantModes[0].levels;

  for (const mode of quantModes) {
    const table = new Map<number, number>([[0, 0]]);
    const keys: number[] = [0];
    const candIdx = new Uint16Array(totalCells);
    let overflowed = false;

    for (let c = 0; c < totalCells; c++) {
      let key = 0;
      for (let f = 0; f < k; f++) {
        const b = frames[f].brightness[c];
        let q = 0;
        for (const thr of mode.thresholds) {
          if (b >= thr) q += 1;
        }
        if (q > 0) {
          key += q * 4 ** f;
        }
      }
      if (key === 0) continue;
      const existing = table.get(key);
      if (existing !== undefined) {
        candIdx[c] = existing;
      } else if (keys.length < 65535) {
        const id = keys.length;
        table.set(key, id);
        keys.push(key);
        candIdx[c] = id;
      } else {
        overflowed = true;
        break;
      }
    }

    uniqueKeys = keys;
    patternIndex = candIdx;
    chosenLevels = mode.levels;
    if (!overflowed) break;
  }

  const patternCount = uniqueKeys.length;
  const carrierCount = activeCarriers.length;
  const patternWeights = new Float32Array(patternCount * carrierCount);

  for (let id = 1; id < patternCount; id++) {
    let packed = uniqueKeys[id];
    const intensities = new Array<number>(k).fill(0);
    for (let f = 0; f < k; f++) {
      const q = packed % 4;
      packed = Math.floor(packed / 4);
      intensities[f] = chosenLevels[q];
    }
    const solved = solveWeightedIntensities(model, intensities, iterations);
    for (let j = 0; j < carrierCount; j++) {
      patternWeights[id * carrierCount + j] = solved[j];
    }
  }

  let peak = 0;
  for (let id = 1; id < patternCount; id++) {
    for (let p = 0; p < model.matrix.length; p++) {
      let s = 0;
      for (let j = 0; j < carrierCount; j++) {
        s += model.matrix[p][j] * patternWeights[id * carrierCount + j];
      }
      if (s > peak) peak = s;
    }
  }

  return {
    carriers: [...activeCarriers],
    posesDeg: model.posesDeg,
    responseMatrix: model.matrix,
    patternIndex,
    patternWeights,
    patternCount,
    carrierCount,
    displayGain: peak > 1e-4 ? Math.min(6, 1 / peak) : 1,
    clarity: computeFrameClarity(Math.max(2, k), illuminant),
  };
}

function packCarrierPool(carriers: readonly GratingCarrierSpec[]): {
  offsets: Uint32Array;
  lens: Uint16Array;
  pool: Uint8Array;
  periodsUm: Float64Array;
} {
  const offsets = new Uint32Array(carriers.length);
  const lens = new Uint16Array(carriers.length);
  const periodsUm = new Float64Array(carriers.length);
  const bytes: number[] = [];
  for (let i = 0; i < carriers.length; i++) {
    offsets[i] = bytes.length;
    const pat = carriers[i].bytes.length > 0 ? carriers[i].bytes : [0x11];
    lens[i] = pat.length;
    periodsUm[i] = carriers[i].periodUm;
    for (const b of pat) bytes.push(b & 0xff);
  }
  return {
    offsets,
    lens,
    pool: Uint8Array.from(bytes.length > 0 ? bytes : [0x11]),
    periodsUm,
  };
}

export interface OpticalLutBuildOptions {
  audit?: boolean;
  /** Render at macOS `MultiviewProjector.Options.burnMaster` (`320 × 1536`, `rasterSize: 768`) for physical burns / ISO export. */
  burnMaster?: boolean;
  radialBins?: number;
  angularBins?: number;
  rasterSize?: number;
}

/**
 * Build the exact CHoloDiscFast LUT payload (`cellKind`, `cellByte`, `cellStep`,
 * `animPatternIndex`, `animPatternWeights`, `animCarrierPeriodsUm`, `useViterbiTrellis`,
 * `stereoCosineWarp`, `stereoSectorCount`) for the Rust native optical encoder.
 */
export function buildOpticalLutPayload(
  doc: StudioDocument,
  composedField: ComposedStudioField,
  animConfig?: AnimationConfig,
  options?: OpticalLutBuildOptions,
): OpticalLutPayload {
  const radialBins = Math.max(1, composedField.radialBins);
  const angularBins = Math.max(1, composedField.angularBins);
  const totalCells = radialBins * angularBins;
  const filler = 0xaa;

  const cellKind = new Uint8Array(totalCells);
  const cellByte = new Uint8Array(totalCells).fill(filler);
  const cellStep = new Uint32Array(totalCells);
  const rowUniformByte = new Int16Array(radialBins).fill(-1);

  const mode: AnimationMode = animConfig?.mode ?? "static3D";
  const illuminant: IlluminantKind = animConfig?.illuminant ?? "whiteFlashlight";
  const projMode: StereoProjectionMode = doc.stereoProjection
    ? doc.stereoProjection === "tangential"
      ? "tangential"
      : doc.stereoProjection === "sector6"
        ? "sectorUpright"
        : "uprightTopArc"
    : (animConfig?.stereoProjectionMode ?? "uprightTopArc");
  const stereoPreset: StereoPresetId =
    animConfig?.stereoPreset ??
    (doc.stereoViewPreset === "ultraBrightPair"
      ? "twoView"
      : doc.stereoViewPreset === "balancedStereo4"
        ? "fourView"
        : doc.stereoViewPreset === "narrowband532" ? "narrowband532" : "continuousFullBand8");

  // Case 1: Tilt flipbook animation (FISTA multi-carrier solved weights)
  if (mode === "tiltFlipbook" && animConfig) {
    const frames = generateAnimationFrames(doc, animConfig, { radialBins, angularBins });
    const solved = solveTiltAnimationWeights(frames, BDR_GRATING_CODEBOOK, illuminant);
    const packed = packCarrierPool(solved.carriers);

    const patternActive = new Uint8Array(solved.patternCount);
    for (let p = 0; p < solved.patternCount; p++) {
      for (let j = 0; j < solved.carrierCount; j++) {
        if (solved.patternWeights[p * solved.carrierCount + j] > 0) {
          patternActive[p] = 1;
          break;
        }
      }
    }

    for (let ri = 0; ri < radialBins; ri++) {
      const rowBase = ri * angularBins;
      let allDark = true;
      for (let ai = 0; ai < angularBins; ai++) {
        const cell = rowBase + ai;
        const pid = solved.patternIndex[cell];
        if (pid > 0 && pid < solved.patternCount && patternActive[pid]) {
          cellKind[cell] = HD_CELL_ANIM;
          allDark = false;
        } else {
          cellKind[cell] = HD_CELL_DARK;
        }
      }
      rowUniformByte[ri] = allDark ? filler : -1;
    }

    return {
      radialBins,
      angularBins,
      rMinMm: composedField.rMinMm,
      rMaxMm: composedField.rMaxMm,
      filler,
      cellKind,
      cellByte,
      cellStep,
      rowUniformByte,
      cellCarrierOffset: null,
      cellCarrierLen: null,
      carrierPool: null,
      hasAnimation: true,
      animCarrierCount: solved.carrierCount,
      animPatternCount: solved.patternCount,
      animPatternIndex: solved.patternIndex,
      animPatternWeights: solved.patternWeights,
      animCarrierPeriodsUm: packed.periodsUm,
      animCarrierOffsets: packed.offsets,
      animCarrierLens: packed.lens,
      animCarrierPool: packed.pool,
      useViterbiTrellis: false,
      stereoCosineWarp: false,
      stereoSectorCount: 1,
      stereoSectorCenterRad: Math.PI / 2,
      trellisDarkPeriodUm: (STRAIGHT_ON_STEREO_DARK_T * CHANNEL_BIT_LENGTH_NM) / 1000,
      trellisBlockGroup: 4,
      stereoMaxBasePeriodUm: 0,
    };
  }

  // Case 2: Stereo Parallax 3D light-field (17PP Viterbi trellis)
  if (doc.renderStyle === "stereoParallax3D" && mode === "static3D") {
    const isFullBand8 = stereoPreset === "continuousFullBand8";
    const isTwoView = stereoPreset === "twoView";
    const carriers = isFullBand8
      ? CONTINUOUS_FULL_BAND_STEREO8_CODEBOOK
      : isTwoView
        ? STRAIGHT_ON_STEREO_PAIR_CODEBOOK
        : buildContinuousTrellisCodebook(32);
    const packed = packCarrierPool(carriers);
    const ac = carriers.length;

    const viewAngles = isFullBand8
      ? FULL_BAND_VIEW_ANGLES_DEG
      : isTwoView
        ? [-6.0, 6.0]
        : stereoPreset === "fourView"
          ? [-12.0, -4.0, 4.0, 12.0]
          : Array.from({ length: 8 }, (_, i) => -14.0 + (28.0 * i) / 7);

    const kViews = viewAngles.length;
    const solverModel =
      !isFullBand8 && !isTwoView
        ? buildTiltResponseModel(
            stereoPreset === "narrowband532" ? "narrowband532" : illuminant,
            carriers,
          )
        : null;

    const has3DTextInBrowser =
      typeof document !== "undefined" &&
      doc.layers.some((l) => l.isVisible && l.kind === "curvedText3D");
    const hasModelLayers =
      doc.layers.some((l) => l.isVisible && l.kind === "model3D") || has3DTextInBrowser;
    const hasNonModelLayers = doc.layers.some(
      (l) =>
        l.isVisible &&
        l.kind !== "model3D" &&
        !(l.kind === "curvedText3D" && has3DTextInBrowser),
    );
    const stereoRadial = options?.burnMaster
      ? BURN_MASTER_OPTIONS.radialBins
      : (options?.radialBins ?? radialBins);
    const stereoAngular = options?.burnMaster
      ? BURN_MASTER_OPTIONS.angularBins
      : (options?.angularBins ?? angularBins);
    const stereoRaster = options?.burnMaster
      ? BURN_MASTER_OPTIONS.rasterSize
      : (options?.rasterSize ?? Math.max(384, Math.min(768, Math.round(stereoRadial * 2.0))));
    const stereoTotal = stereoRadial * stereoAngular;
    const sectorCount = Math.max(1, Math.round(animConfig?.stereoSectorCount ?? 6));

    let auditDepths: Float32Array[] | undefined;
    let viewBright: Float32Array[];
    let viewTintPerView: Uint8Array[] | null = null;
    let fallbackTint: Uint8Array | null = null;
    let centerBrightness: Float32Array | undefined;

    if (hasModelLayers) {
      // True macOS-parity per-view 3D triangle mesh stereo projection:
      // smooth per-pixel Phong normals, per-view rotating viewDir GGX + Fresnel + 0.02 shadow floor,
      // direct 3D vertex projection (x + z * tan(tau) * 1.6), anti-aliased polar sampling at burnMaster.
      const nonModelField = hasNonModelLayers
        ? composeStudioField(doc, {
            radialBins: stereoRadial,
            angularBins: stereoAngular,
            skipModels: true,
            skipText: has3DTextInBrowser,
          })
        : null;
      const proj = projectStereoParallaxViews(
        doc,
        viewAngles,
        (layer) => layer.customMesh ?? getBuiltInShapeMesh(layer.modelId ?? "star"),
        {
          radialBins: stereoRadial,
          angularBins: stereoAngular,
          rasterSize: stereoRaster,
          projectionMode: projMode,
          stereoSectorCount: sectorCount,
          stereoParallaxGain: MACOS_STEREO_PARALLAX_GAIN,
          balanceSidewalls: isFullBand8 && doc.format === "bdr",
          nonModelField,
        },
      );
      if (options?.audit && isFullBand8) auditDepths = proj.viewDepth;
      viewBright = proj.viewBright;
      viewTintPerView = proj.viewTint;
      centerBrightness = proj.centerBrightness;
    } else {
      // Pure 2D / curved-text project: forward Z-buffered stereo splatting at full stereo gain.
      const srcField =
        stereoRadial !== composedField.radialBins || stereoAngular !== composedField.angularBins
          ? composeStudioField(doc, { radialBins: stereoRadial, angularBins: stereoAngular })
          : composedField;
      const rMin = srcField.rMinMm;
      const rSpan = Math.max(1e-6, srcField.rMaxMm - rMin);
      const twoPi = Math.PI * 2;
      const sectorStep = twoPi / sectorCount;

      viewBright = Array.from({ length: kViews }, () => new Float32Array(stereoTotal));
      const viewDepth = Array.from({ length: kViews }, () => new Float32Array(stereoTotal).fill(-1e9));
      fallbackTint = new Uint8Array(stereoTotal);
      const cellBestDepth = new Float32Array(stereoTotal).fill(-1e9);

      const cosA = new Float64Array(stereoAngular);
      const sinA = new Float64Array(stereoAngular);
      for (let ai = 0; ai < stereoAngular; ai++) {
        const th = ((ai + 0.5) / stereoAngular) * twoPi;
        cosA[ai] = Math.cos(th);
        sinA[ai] = Math.sin(th);
      }
      const tanGains = viewAngles.map(
        (deg) => Math.tan((deg * Math.PI) / 180) * MACOS_STEREO_PARALLAX_GAIN,
      );

      for (let ri = 0; ri < stereoRadial; ri++) {
        const rowBase = ri * stereoAngular;
        const rMm = rMin + ((ri + 0.5) / stereoRadial) * rSpan;
        for (let ai = 0; ai < stereoAngular; ai++) {
          const srcCell = rowBase + ai;
          const bSrc = srcField.field[srcCell];
          if (bSrc < 0.05) continue;

          const pz = Math.max(-10, Math.min(10, srcField.depthMap[srcCell]));
          const tintSrc = srcField.tintMap[srcCell] ?? 0;
          const px = rMm * cosA[ai];
          const py = rMm * sinA[ai];

          let hx = 1.0;
          let hy = 0.0;
          if (projMode === "sectorUpright") {
            const phi = Math.atan2(py, px);
            const anchor = Math.PI / 2;
            const angleC = anchor + Math.round((phi - anchor) / sectorStep) * sectorStep;
            hx = Math.sin(angleC);
            hy = -Math.cos(angleC);
          } else if (projMode === "tangential") {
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
            if (qr < rMin || qr >= srcField.rMaxMm) continue;

            const rf = ((qr - rMin) / rSpan) * stereoRadial - 0.5;
            let qth = Math.atan2(qy, qx);
            if (qth < 0) qth += twoPi;
            const af = (qth / twoPi) * stereoAngular - 0.5;

            const r0 = Math.floor(rf);
            const a0 = Math.floor(af);
            const vb = viewBright[v];
            const vd = viewDepth[v];

            for (let dr = 0; dr <= 1; dr++) {
              const dri = r0 + dr;
              if (dri < 0 || dri >= stereoRadial) continue;
              const dstRow = dri * stereoAngular;
              for (let da = 0; da <= 1; da++) {
                const dai = ((a0 + da) % stereoAngular + stereoAngular) % stereoAngular;
                const dst = dstRow + dai;
                if (pz > vd[dst] || (pz === vd[dst] && bSrc > vb[dst])) {
                  vd[dst] = pz;
                  vb[dst] = bSrc;
                  if (pz > cellBestDepth[dst]) {
                    cellBestDepth[dst] = pz;
                    fallbackTint[dst] = tintSrc;
                  }
                }
              }
            }
          }
        }
      }
      centerBrightness = srcField.field;
    }

    // Exact macOS MultiviewProjector adaptive quantization ladder with 11-stop smooth-gradient head
    // + 4x4 Bayer ordered dithering so curved 3D surfaces render continuously with zero contour bands.
    const gamma = isTwoView ? 1.05 : isFullBand8 ? 1.1 : 1.35;
    const levelCandidates: number[][] = isTwoView
      ? [[0.0, ...Array.from({ length: 15 }, (_, i) => 0.1 + (0.9 * i) / 14)]]
      : isFullBand8
        ? [
            [0.0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1.0],
            [0.0, 0.14, 0.28, 0.42, 0.56, 0.7, 0.85, 1.0],
            [0.0, 0.2, 0.4, 0.6, 0.8, 1.0],
            [0.0, 0.25, 0.5, 0.75, 1.0],
            [0.0, 0.34, 0.67, 1.0],
            [0.0, 0.52, 1.0],
          ]
        : kViews <= 2
          ? [[0.0, 0.16, 0.3, 0.44, 0.58, 0.72, 0.86, 1.0]]
          : kViews <= 4
            ? [[0.0, 0.28, 0.52, 0.76, 1.0]]
            : [[0.0, 0.52, 1.0]];

    // Subtle 4x4 Bayer ordered dither matrix normalized to [-0.42, +0.42] quantization steps
    const BAYER4 = [
      0, 8, 2, 10,
      12, 4, 14, 6,
      3, 11, 1, 9,
      15, 7, 13, 5,
    ];

    const centerIdx = Math.floor(kViews / 2);
    let animPatternIndex = new Uint16Array(stereoTotal);
    let weightRows: number[][] = [new Array<number>(ac).fill(0)];
    let fittedExact = false;

    for (let ci = 0; ci < levelCandidates.length; ci++) {
      const candidate = levelCandidates[ci];
      const maxQuant = candidate.length - 1;
      const linearLevels = candidate.map((v) => (v > 0 ? Math.pow(v, gamma) : 0.0));
      const keyToId = new Map<string, number>([["0", 0]]);
      const rows: number[][] = [new Array<number>(ac).fill(0)];
      const patIdx = new Uint16Array(stereoTotal);
      let overflowed = false;

      for (let ri = 0; ri < stereoRadial && !overflowed; ri++) {
        const rowBase = ri * stereoAngular;
        const bayerRow = (ri & 3) * 4;
        for (let ai = 0; ai < stereoAngular; ai++) {
          const cell = rowBase + ai;
          const ditherStep = (BAYER4[bayerRow + (ai & 3)] / 16 - 0.46875) * 0.75;
          let anyLit = false;
          let quantStr = "";
          const qArr = new Array<number>(kViews);
          const vTintArr = new Array<number>(kViews);
          const fallbackCellTint = fallbackTint ? fallbackTint[cell] : 0;

          for (let v = 0; v < kViews; v++) {
            const b = viewBright[v][cell];
            let q = 0;
            let vt = 0;
            if (b >= 0.05) {
              anyLit = true;
              vt = viewTintPerView ? (viewTintPerView[v][cell] ?? 0) : fallbackCellTint;
              const scaled = ((b - 0.05) / 0.95) * (maxQuant - 1) + 1 + ditherStep;
              q = Math.min(maxQuant, Math.max(1, Math.round(scaled)));
            }
            qArr[v] = q;
            vTintArr[v] = vt;
            quantStr += v === 0 ? `${q}:${vt}` : `,${q}:${vt}`;
          }
          if (!anyLit) continue;

          const key = quantStr;
          let pid = keyToId.get(key);
          if (pid === undefined) {
            if (rows.length >= 65535) {
              overflowed = true;
              break;
            }
            pid = rows.length;
            keyToId.set(key, pid);
            const lin = qArr.map((q) => linearLevels[q]);
            let row: number[];
            if (isFullBand8) {
              // Per-view tint weighting matching macOS MultiviewProjector.swift:1016-1029 & 1166-1167:
              // overlapping prismSolar (even views) and prismNebula (odd views) preserve both tints cleanly.
              row = lin.map((val, f) => {
                const tName = TINT_CODE_TO_NAME[vTintArr[f]] ?? "neutral";
                if (tName === "prismMotion") {
                  return val > 0 ? val * 0.42 : 0;
                }
                const profile =
                  FULL_BAND_8_TINT_PROFILES[tName] ?? FULL_BAND_8_TINT_PROFILES.neutral;
                return val * profile[f];
              });
              const sum = row.reduce((a, b) => a + b, 0);
              if (sum > 1) row = row.map((x) => x / sum);
            } else if (isTwoView) {
              row = [0.5 * lin[0], 0.5 * lin[1]];
            } else if (solverModel) {
              row = solveWeightedIntensities(solverModel, lin, 160);
            } else {
              row = new Array<number>(ac).fill(0);
            }
            rows.push(row);
          }
          patIdx[cell] = pid;
        }
      }

      if (!overflowed || (!isFullBand8 && ci === levelCandidates.length - 1)) {
        animPatternIndex = patIdx;
        weightRows = rows;
        fittedExact = true;
        break;
      }
    }

    // Guaranteed-safe effective-weight fallback for dense multi-tint 8-view scenes (3^8 = 6,561 < 65,535)
    if (isFullBand8 && !fittedExact) {
      const weightPalettes = [
        [0.0, 0.06, 0.125, 0.19, 0.25, 0.33, 0.42],
        [0.0, 0.125, 0.25, 0.33, 0.42],
        [0.0, 0.125, 0.25, 0.42],
        [0.0, 0.18, 0.42],
      ];
      for (let wi = 0; wi < weightPalettes.length; wi++) {
        const stops = weightPalettes[wi];
        const keyToId = new Map<string, number>([["0", 0]]);
        const rows: number[][] = [new Array<number>(ac).fill(0)];
        const patIdx = new Uint16Array(stereoTotal);
        let overflowed = false;

        for (let cell = 0; cell < stereoTotal; cell++) {
          let anyLit = false;
          let key = "";
          const qArr = new Array<number>(kViews);
          const cellTintCode = viewTintPerView ? viewTintPerView[centerIdx][cell] : (fallbackTint ? fallbackTint[cell] : 0);
          const tintName = TINT_CODE_TO_NAME[cellTintCode] ?? "neutral";
          const profile = FULL_BAND_8_TINT_PROFILES[tintName] ?? FULL_BAND_8_TINT_PROFILES.neutral;

          for (let v = 0; v < kViews; v++) {
            const b = viewBright[v][cell];
            let bestIdx = 0;
            if (b >= 0.05 && profile[v] > 1e-6) {
              const eff = profile[v] * Math.pow(b, gamma);
              let bestDist = Math.abs(eff - stops[0]);
              for (let si = 1; si < stops.length; si++) {
                const d = Math.abs(eff - stops[si]);
                if (d < bestDist) {
                  bestDist = d;
                  bestIdx = si;
                }
              }
              if (bestIdx > 0) anyLit = true;
            }
            qArr[v] = bestIdx;
            key += v === 0 ? `${bestIdx}` : `,${bestIdx}`;
          }
          if (!anyLit) continue;

          let pid = keyToId.get(key);
          if (pid === undefined) {
            if (rows.length >= 65535) {
              overflowed = true;
              break;
            }
            pid = rows.length;
            keyToId.set(key, pid);
            let row = qArr.map((q) => stops[q]);
            const sum = row.reduce((a, b) => a + b, 0);
            if (sum > 1) row = row.map((x) => x / sum);
            rows.push(row);
          }
          patIdx[cell] = pid;
        }

        if (!overflowed || wi === weightPalettes.length - 1) {
          animPatternIndex = patIdx;
          weightRows = rows;
          break;
        }
      }
    }

    const stereoCellKind = new Uint8Array(stereoTotal);
    const stereoCellByte = new Uint8Array(stereoTotal).fill(filler);
    const stereoCellStep = new Uint32Array(stereoTotal);
    const stereoRowUniformByte = new Int16Array(stereoRadial).fill(-1);

    for (let ri = 0; ri < stereoRadial; ri++) {
      const rowBase = ri * stereoAngular;
      let allDark = true;
      for (let ai = 0; ai < stereoAngular; ai++) {
        const cell = rowBase + ai;
        if (animPatternIndex[cell] > 0) {
          stereoCellKind[cell] = HD_CELL_ANIM;
          allDark = false;
        } else {
          stereoCellKind[cell] = HD_CELL_DARK;
        }
      }
      stereoRowUniformByte[ri] = allDark ? filler : -1;
    }

    const animPatternCount = weightRows.length;
    const animPatternWeights = new Float32Array(animPatternCount * ac);
    for (let p = 0; p < animPatternCount; p++) {
      for (let j = 0; j < ac; j++) {
        animPatternWeights[p * ac + j] = weightRows[p][j] ?? 0;
      }
    }

    const disableCosineWarp = isFullBand8;
    const stereoCosineWarp = !disableCosineWarp && projMode !== "tangential";
    const stereoSectorCount =
      !disableCosineWarp && projMode === "sectorUpright" ? sectorCount : 1;
    // Always anchor sector centers at 12 o'clock (π/2) so 12:00 and 6:00 never lie on a seam.
    const stereoSectorCenterRad = Math.PI / 2;
    const maxBasePeriodUm = stereoCosineWarp
      ? Math.max(...carriers.map((c) => c.periodUm))
      : 0.0;

    return {
      radialBins: stereoRadial,
      angularBins: stereoAngular,
      rMinMm: composedField.rMinMm,
      rMaxMm: composedField.rMaxMm,
      filler,
      cellKind: stereoCellKind,
      cellByte: stereoCellByte,
      cellStep: stereoCellStep,
      rowUniformByte: stereoRowUniformByte,
      cellCarrierOffset: null,
      cellCarrierLen: null,
      carrierPool: null,
      hasAnimation: true,
      animCarrierCount: ac,
      animPatternCount,
      animPatternIndex,
      animPatternWeights,
      animCarrierPeriodsUm: packed.periodsUm,
      animCarrierOffsets: packed.offsets,
      animCarrierLens: packed.lens,
      animCarrierPool: packed.pool,
      useViterbiTrellis: true,
      stereoCosineWarp,
      stereoSectorCount,
      stereoSectorCenterRad,
      trellisDarkPeriodUm:
        ((isFullBand8 ? FULL_BAND_STEREO_DARK_T : STRAIGHT_ON_STEREO_DARK_T) * CHANNEL_BIT_LENGTH_NM) /
        1000,
      trellisBlockGroup: 4,
      stereoMaxBasePeriodUm: maxBasePeriodUm,
      parallax: auditDepths && auditParallax(animPatternIndex, animPatternWeights, auditDepths, viewAngles),
      centerBrightness,
    };
  }

  // Case 3: Static Sculpted 3D / Crisp Hologram / Turntable LUT
  let activeBrightness = composedField.field;
  let activeDepth = composedField.depthMap;
  if (mode === "turntable" && animConfig) {
    const frames = generateAnimationFrames(doc, animConfig, { radialBins, angularBins });
    if (frames.length > 0) {
      const mergedB = new Float32Array(totalCells);
      const mergedD = new Float32Array(totalCells);
      const views = Math.max(1, Math.round(doc.views));
      const binsPerView = Math.max(1, Math.floor(angularBins / views));
      for (let ri = 0; ri < radialBins; ri++) {
        for (let ai = 0; ai < angularBins; ai++) {
          const view = Math.floor(ai / binsPerView);
          const src = frames[view % frames.length];
          const off = ri * angularBins + ai;
          mergedB[off] = src.brightness[off];
          mergedD[off] = src.depthMap[off];
        }
      }
      activeBrightness = mergedB;
      activeDepth = mergedD;
    }
  }

  const crisp = doc.renderStyle === "crispHologram";
  const sculpted = doc.renderStyle === "sculpted3D";
  const visibleLayers = doc.layers.filter((l) => l.isVisible);
  const crispTargetUm =
    visibleLayers.length > 0 && visibleLayers[0].carrierPeriodUm > 0.3
      ? visibleLayers[0].carrierPeriodUm
      : 1.19;
  const defaultCell = solveGratingCell({ targetPeriodUm: crispTargetUm, brilliance: 1.0 });
  const carriers: GratingCarrierSpec[] = sculpted
    ? [...SCULPTED_CARRIER_LADDER]
    : [
        {
          id: "primary",
          label: defaultCell.carrier.label,
          periodT: 16,
          periodTExact: 16,
          periodUm: defaultCell.carrier.periodUm,
          bytes: defaultCell.carrier.bytes.length > 0 ? defaultCell.carrier.bytes : [0x0b, 0x72],
        },
      ];

  const hasMulti = carriers.some((c) => c.bytes.length > 1);
  const packedStatic = packCarrierPool(carriers);
  const cellCarrierOffset = hasMulti ? new Uint32Array(totalCells) : null;
  const cellCarrierLen = hasMulti ? new Uint16Array(totalCells) : null;
  const carrierPool = hasMulti ? packedStatic.pool : null;

  for (let ri = 0; ri < radialBins; ri++) {
    const rowBase = ri * angularBins;
    let allUniform = true;
    let uniformByte = -2;

    for (let ai = 0; ai < angularBins; ai++) {
      const cell = rowBase + ai;
      const b = activeBrightness[cell];
      if ((crisp && b < 0.08) || (!crisp && b <= 0.0)) {
        cellKind[cell] = HD_CELL_DARK;
        cellByte[cell] = filler;
        cellStep[cell] = 0;
        if (uniformByte === -2) uniformByte = filler;
        else if (uniformByte !== filler) allUniform = false;
        continue;
      }

      let carrierIdx = 0;
      if (sculpted) {
        const leftAi = (ai + angularBins - 1) % angularBins;
        const rightAi = (ai + 1) % angularBins;
        const bL = activeBrightness[rowBase + leftAi];
        const bR = activeBrightness[rowBase + rightAi];
        const zC = activeDepth[cell];
        const zL = bL > 0.02 ? activeDepth[rowBase + leftAi] : zC;
        const zR = bR > 0.02 ? activeDepth[rowBase + rightAi] : zC;
        const rMm = composedField.rMinMm + ((ri + 0.5) / radialBins) * (composedField.rMaxMm - composedField.rMinMm);
        const dsMm = Math.max(0.05, ((2 * Math.PI * rMm) / angularBins) * (bL > 0.02 && bR > 0.02 ? 2 : 1));
        // Outward surface tangent normal component n_t = -∂z/∂s / sqrt(1 + (∂z/∂s)^2)
        const slope = (zR - zL) / dsMm;
        const nT = Math.max(-1, Math.min(1, -slope / Math.hypot(1, slope)));
        carrierIdx = Math.max(0, Math.min(carriers.length - 1, Math.round((nT + 1) * 4)));
      }

      const pat = carriers[carrierIdx].bytes;
      const isSingle = pat.length === 1;
      const isConst = (crisp && b >= 0.45) || (!crisp && b >= 1.0);

      if (isConst) {
        if (isSingle) {
          cellKind[cell] = HD_CELL_CONST_BYTE;
          cellByte[cell] = pat[0];
          cellStep[cell] = 0;
          if (uniformByte === -2) uniformByte = pat[0];
          else if (uniformByte !== pat[0]) allUniform = false;
        } else {
          cellKind[cell] = HD_CELL_CONST_MULTI;
          cellByte[cell] = filler;
          cellStep[cell] = 0;
          if (cellCarrierOffset && cellCarrierLen) {
            cellCarrierOffset[cell] = packedStatic.offsets[carrierIdx];
            cellCarrierLen[cell] = packedStatic.lens[carrierIdx];
          }
          allUniform = false;
        }
        continue;
      }

      const scaled = Math.round(Math.max(0, Math.min(1, b)) * 4_294_967_296);
      if (scaled <= 0) {
        cellKind[cell] = HD_CELL_DARK;
        cellByte[cell] = filler;
        cellStep[cell] = 0;
        if (uniformByte === -2) uniformByte = filler;
        else if (uniformByte !== filler) allUniform = false;
      } else if (scaled >= 4_294_967_296) {
        if (isSingle) {
          cellKind[cell] = HD_CELL_CONST_BYTE;
          cellByte[cell] = pat[0];
          cellStep[cell] = 0;
          if (uniformByte === -2) uniformByte = pat[0];
          else if (uniformByte !== pat[0]) allUniform = false;
        } else {
          cellKind[cell] = HD_CELL_CONST_MULTI;
          cellByte[cell] = filler;
          cellStep[cell] = 0;
          if (cellCarrierOffset && cellCarrierLen) {
            cellCarrierOffset[cell] = packedStatic.offsets[carrierIdx];
            cellCarrierLen[cell] = packedStatic.lens[carrierIdx];
          }
          allUniform = false;
        }
      } else {
        cellStep[cell] = scaled >>> 0;
        allUniform = false;
        if (isSingle) {
          cellKind[cell] = HD_CELL_DITHER_SINGLE;
          cellByte[cell] = pat[0];
        } else {
          cellKind[cell] = HD_CELL_DITHER_MULTI;
          cellByte[cell] = filler;
          if (cellCarrierOffset && cellCarrierLen) {
            cellCarrierOffset[cell] = packedStatic.offsets[carrierIdx];
            cellCarrierLen[cell] = packedStatic.lens[carrierIdx];
          }
        }
      }
    }
    rowUniformByte[ri] = allUniform && uniformByte >= 0 ? uniformByte : -1;
  }

  return {
    radialBins,
    angularBins,
    rMinMm: composedField.rMinMm,
    rMaxMm: composedField.rMaxMm,
    filler,
    cellKind,
    cellByte,
    cellStep,
    rowUniformByte,
    cellCarrierOffset,
    cellCarrierLen,
    carrierPool,
    hasAnimation: false,
    animCarrierCount: 0,
    animPatternCount: 0,
    animPatternIndex: new Uint16Array(0),
    animPatternWeights: new Float32Array(0),
    animCarrierPeriodsUm: new Float64Array(0),
    animCarrierOffsets: new Uint32Array(0),
    animCarrierLens: new Uint16Array(0),
    animCarrierPool: new Uint8Array(0),
    useViterbiTrellis: false,
    stereoCosineWarp: false,
    stereoSectorCount: 1,
    stereoSectorCenterRad: Math.PI / 2,
    trellisDarkPeriodUm: (STRAIGHT_ON_STEREO_DARK_T * CHANNEL_BIT_LENGTH_NM) / 1000,
    trellisBlockGroup: 4,
    stereoMaxBasePeriodUm: 0,
  };
}

// ============================================================================
// 4. Multi-Format 3D & Gaussian Splat Parsers (.glb, .ply, .splat, Depth Relief)
// ============================================================================

interface GltfAccessor {
  bufferView?: number;
  byteOffset?: number;
  componentType: number;
  count: number;
  type: string;
}

interface GltfBufferView {
  buffer: number;
  byteOffset?: number;
  byteLength: number;
  byteStride?: number;
}

interface GltfPrimitive {
  attributes?: Record<string, number>;
  indices?: number;
  mode?: number;
}

interface GltfMesh {
  primitives?: GltfPrimitive[];
}

interface GltfNode {
  mesh?: number;
  children?: number[];
  matrix?: number[];
  translation?: number[];
  rotation?: number[];
  scale?: number[];
}

interface GltfDocument {
  accessors?: GltfAccessor[];
  bufferViews?: GltfBufferView[];
  meshes?: GltfMesh[];
  nodes?: GltfNode[];
  scenes?: Array<{ nodes?: number[] }>;
  scene?: number;
}

function mat4Identity(): Float64Array {
  const m = new Float64Array(16);
  m[0] = 1;
  m[5] = 1;
  m[10] = 1;
  m[15] = 1;
  return m;
}

function mat4Multiply(a: Float64Array, b: Float64Array): Float64Array {
  const out = new Float64Array(16);
  for (let col = 0; col < 4; col++) {
    for (let row = 0; row < 4; row++) {
      let s = 0;
      for (let k = 0; k < 4; k++) s += a[k * 4 + row] * b[col * 4 + k];
      out[col * 4 + row] = s;
    }
  }
  return out;
}

function mat4FromTRS(t?: number[], r?: number[], s?: number[]): Float64Array {
  const tx = t?.[0] ?? 0;
  const ty = t?.[1] ?? 0;
  const tz = t?.[2] ?? 0;
  const qx = r?.[0] ?? 0;
  const qy = r?.[1] ?? 0;
  const qz = r?.[2] ?? 0;
  const qw = r?.[3] ?? 1;
  const sx = s?.[0] ?? 1;
  const sy = s?.[1] ?? 1;
  const sz = s?.[2] ?? 1;

  const x2 = qx + qx;
  const y2 = qy + qy;
  const z2 = qz + qz;
  const xx = qx * x2;
  const xy = qx * y2;
  const xz = qx * z2;
  const yy = qy * y2;
  const yz = qy * z2;
  const zz = qz * z2;
  const wx = qw * x2;
  const wy = qw * y2;
  const wz = qw * z2;

  const m = new Float64Array(16);
  m[0] = (1 - (yy + zz)) * sx;
  m[1] = (xy + wz) * sx;
  m[2] = (xz - wy) * sx;
  m[3] = 0;
  m[4] = (xy - wz) * sy;
  m[5] = (1 - (xx + zz)) * sy;
  m[6] = (yz + wx) * sy;
  m[7] = 0;
  m[8] = (xz + wy) * sz;
  m[9] = (yz - wx) * sz;
  m[10] = (1 - (xx + yy)) * sz;
  m[11] = 0;
  m[12] = tx;
  m[13] = ty;
  m[14] = tz;
  m[15] = 1;
  return m;
}

/** Parse binary glTF 2.0 (.glb) into a normalized TriangleMesh. */
export function parseGlbMesh(buffer: ArrayBuffer, name = "model.glb"): TriangleMesh {
  if (buffer.byteLength < 20) {
    throw new Error(`Invalid GLB file "${name}": file too short.`);
  }
  const dv = new DataView(buffer);
  const magic = dv.getUint32(0, true);
  if (magic !== 0x46546c67) {
    throw new Error(`Invalid GLB file "${name}": missing glTF magic header.`);
  }
  const version = dv.getUint32(4, true);
  if (version !== 2) {
    throw new Error(`Unsupported glTF version ${version} in "${name}".`);
  }

  let offset = 12;
  let jsonDoc: GltfDocument | null = null;
  let binOffset = -1;
  let binLength = 0;

  while (offset + 8 <= buffer.byteLength) {
    const chunkLen = dv.getUint32(offset, true);
    const chunkType = dv.getUint32(offset + 4, true);
    const dataStart = offset + 8;
    if (dataStart + chunkLen > buffer.byteLength) break;
    if (chunkType === 0x4e4f534a) {
      const jsonText = new TextDecoder().decode(new Uint8Array(buffer, dataStart, chunkLen));
      jsonDoc = JSON.parse(jsonText) as GltfDocument;
    } else if (chunkType === 0x004e4942) {
      binOffset = dataStart;
      binLength = chunkLen;
    }
    offset = dataStart + chunkLen;
  }

  if (!jsonDoc || binOffset < 0) {
    throw new Error(`GLB "${name}" is missing JSON or BIN chunk.`);
  }

  const accessors = jsonDoc.accessors ?? [];
  const bufferViews = jsonDoc.bufferViews ?? [];
  const meshes = jsonDoc.meshes ?? [];
  const nodes = jsonDoc.nodes ?? [];

  const positions: number[] = [];
  const indices: number[] = [];

  const appendPrimitive = (prim: GltfPrimitive, worldMat: Float64Array) => {
    if (prim.mode !== undefined && prim.mode !== 4) return; // triangles only
    const posAccIdx = prim.attributes?.POSITION;
    if (posAccIdx === undefined) return;
    const posAcc = accessors[posAccIdx];
    if (!posAcc || posAcc.bufferView === undefined || posAcc.componentType !== 5126) return;
    const posView = bufferViews[posAcc.bufferView];
    if (!posView) return;

    const stride = posView.byteStride && posView.byteStride >= 12 ? posView.byteStride : 12;
    const baseByte = binOffset + (posView.byteOffset ?? 0) + (posAcc.byteOffset ?? 0);
    const vertBase = positions.length / 3;

    for (let i = 0; i < posAcc.count; i++) {
      const pOff = baseByte + i * stride;
      if (pOff + 12 > binOffset + binLength) break;
      const x = dv.getFloat32(pOff, true);
      const y = dv.getFloat32(pOff + 4, true);
      const z = dv.getFloat32(pOff + 8, true);
      const tx = worldMat[0] * x + worldMat[4] * y + worldMat[8] * z + worldMat[12];
      const ty = worldMat[1] * x + worldMat[5] * y + worldMat[9] * z + worldMat[13];
      const tz = worldMat[2] * x + worldMat[6] * y + worldMat[10] * z + worldMat[14];
      positions.push(tx, ty, tz);
    }

    if (prim.indices !== undefined) {
      const idxAcc = accessors[prim.indices];
      if (!idxAcc || idxAcc.bufferView === undefined) return;
      const idxView = bufferViews[idxAcc.bufferView];
      if (!idxView) return;
      const compSize = idxAcc.componentType === 5121 ? 1 : idxAcc.componentType === 5123 ? 2 : 4;
      const iStride = idxView.byteStride && idxView.byteStride >= compSize ? idxView.byteStride : compSize;
      const iBase = binOffset + (idxView.byteOffset ?? 0) + (idxAcc.byteOffset ?? 0);
      for (let i = 0; i < idxAcc.count; i++) {
        const io = iBase + i * iStride;
        if (io + compSize > binOffset + binLength) break;
        const val =
          idxAcc.componentType === 5121
            ? dv.getUint8(io)
            : idxAcc.componentType === 5123
              ? dv.getUint16(io, true)
              : dv.getUint32(io, true);
        indices.push(vertBase + val);
      }
    } else {
      for (let i = 0; i + 2 < posAcc.count; i += 3) {
        indices.push(vertBase + i, vertBase + i + 1, vertBase + i + 2);
      }
    }
  };

  const walkNode = (nodeIdx: number, parentMat: Float64Array) => {
    const node = nodes[nodeIdx];
    if (!node) return;
    const localMat =
      node.matrix && node.matrix.length === 16
        ? Float64Array.from(node.matrix)
        : mat4FromTRS(node.translation, node.rotation, node.scale);
    const worldMat = mat4Multiply(parentMat, localMat);
    if (node.mesh !== undefined && meshes[node.mesh]) {
      for (const prim of meshes[node.mesh].primitives ?? []) {
        appendPrimitive(prim, worldMat);
      }
    }
    for (const child of node.children ?? []) {
      walkNode(child, worldMat);
    }
  };

  const activeScene = jsonDoc.scenes?.[jsonDoc.scene ?? 0];
  if (activeScene?.nodes && activeScene.nodes.length > 0) {
    const idMat = mat4Identity();
    for (const rootIdx of activeScene.nodes) walkNode(rootIdx, idMat);
  } else {
    const idMat = mat4Identity();
    for (const m of meshes) {
      for (const prim of m.primitives ?? []) appendPrimitive(prim, idMat);
    }
  }

  if (indices.length < 3 || positions.length < 9) {
    throw new Error(`No triangle geometry found in GLB "${name}".`);
  }

  return normalizeMesh({
    name,
    positions: Float32Array.from(positions),
    indices: Uint32Array.from(indices),
  });
}

interface RawSplatPoint {
  x: number;
  y: number;
  z: number;
  sx: number;
  sy: number;
  sz: number;
  rw: number;
  rx: number;
  ry: number;
  rz: number;
  opacity: number;
}

function splatPointsToMicroQuadMesh(points: readonly RawSplatPoint[], name: string, maxSplats = 12000): TriangleMesh {
  if (points.length === 0) {
    throw new Error(`No visible points found in splat file "${name}".`);
  }
  // Subsample evenly if needed (prioritizing stride across sorted-by-importance splats)
  let selected: readonly RawSplatPoint[] = points;
  if (points.length > maxSplats) {
    const step = points.length / maxSplats;
    const sampled: RawSplatPoint[] = [];
    for (let i = 0; i < maxSplats; i++) {
      sampled.push(points[Math.min(points.length - 1, Math.floor(i * step))]);
    }
    selected = sampled;
  }

  // Estimate bounding scale so point-cloud / splat quads stay crisp relative to object radius
  let minX = Infinity,
    minY = Infinity,
    minZ = Infinity;
  let maxX = -Infinity,
    maxY = -Infinity,
    maxZ = -Infinity;
  for (const pt of selected) {
    if (pt.x < minX) minX = pt.x;
    if (pt.y < minY) minY = pt.y;
    if (pt.z < minZ) minZ = pt.z;
    if (pt.x > maxX) maxX = pt.x;
    if (pt.y > maxY) maxY = pt.y;
    if (pt.z > maxZ) maxZ = pt.z;
  }
  const diag = Math.hypot(maxX - minX, maxY - minY, maxZ - minZ) || 1;
  const fallbackRadius = diag * 0.012;
  const maxQuadRadius = diag * 0.045;

  const positions = new Float32Array(selected.length * 12); // 4 verts * 3 coords
  const indices = new Uint32Array(selected.length * 6); // 2 tris * 3 indices

  for (let i = 0; i < selected.length; i++) {
    const s = selected[i];
    const qLen = Math.hypot(s.rw, s.rx, s.ry, s.rz);
    const w = qLen > 1e-6 ? s.rw / qLen : 1;
    const x = qLen > 1e-6 ? s.rx / qLen : 0;
    const y = qLen > 1e-6 ? s.ry / qLen : 0;
    const z = qLen > 1e-6 ? s.rz / qLen : 0;

    // Local X and Y basis vectors from quaternion
    const rx = Math.max(fallbackRadius * 0.35, Math.min(maxQuadRadius, s.sx > 0 ? s.sx : fallbackRadius));
    const ry = Math.max(fallbackRadius * 0.35, Math.min(maxQuadRadius, s.sy > 0 ? s.sy : fallbackRadius));

    const ux = (1 - 2 * (y * y + z * z)) * rx;
    const uy = 2 * (x * y + w * z) * rx;
    const uz = 2 * (x * z - w * y) * rx;

    const vx = 2 * (x * y - w * z) * ry;
    const vy = (1 - 2 * (x * x + z * z)) * ry;
    const vz = 2 * (y * z + w * x) * ry;

    const po = i * 12;
    positions[po] = s.x - ux - vx;
    positions[po + 1] = s.y - uy - vy;
    positions[po + 2] = s.z - uz - vz;

    positions[po + 3] = s.x + ux - vx;
    positions[po + 4] = s.y + uy - vy;
    positions[po + 5] = s.z + uz - vz;

    positions[po + 6] = s.x + ux + vx;
    positions[po + 7] = s.y + uy + vy;
    positions[po + 8] = s.z + uz + vz;

    positions[po + 9] = s.x - ux + vx;
    positions[po + 10] = s.y - uy + vy;
    positions[po + 11] = s.z - uz + vz;

    const vb = i * 4;
    const io = i * 6;
    indices[io] = vb;
    indices[io + 1] = vb + 1;
    indices[io + 2] = vb + 2;
    indices[io + 3] = vb;
    indices[io + 4] = vb + 2;
    indices[io + 5] = vb + 3;
  }

  return normalizeMesh({ name, positions, indices });
}

function plyTypeByteSize(typeName: string): number {
  switch (typeName) {
    case "char":
    case "int8":
    case "uchar":
    case "uint8":
      return 1;
    case "short":
    case "int16":
    case "ushort":
    case "uint16":
      return 2;
    case "int":
    case "int32":
    case "uint":
    case "uint32":
    case "float":
    case "float32":
      return 4;
    case "double":
    case "float64":
      return 8;
    default:
      return 4;
  }
}

function readPlyScalar(dv: DataView, offset: number, typeName: string, littleEndian: boolean): number {
  switch (typeName) {
    case "char":
    case "int8":
      return dv.getInt8(offset);
    case "uchar":
    case "uint8":
      return dv.getUint8(offset);
    case "short":
    case "int16":
      return dv.getInt16(offset, littleEndian);
    case "ushort":
    case "uint16":
      return dv.getUint16(offset, littleEndian);
    case "int":
    case "int32":
      return dv.getInt32(offset, littleEndian);
    case "uint":
    case "uint32":
      return dv.getUint32(offset, littleEndian);
    case "double":
    case "float64":
      return dv.getFloat64(offset, littleEndian);
    default:
      return dv.getFloat32(offset, littleEndian);
  }
}

/**
 * Parse ASCII or binary little-endian PLY meshes AND 3D Gaussian Splat (.ply) point clouds.
 * Splat / point-cloud PLYs are converted into oriented 3D micro-quads for optical rasterization.
 */
export function parsePlyMeshOrSplat(
  buffer: ArrayBuffer,
  name = "model.ply",
): { mesh: TriangleMesh; isSplat: boolean; pointCount: number } {
  const bytes = new Uint8Array(buffer);
  const maxHeaderScan = Math.min(bytes.length, 65536);
  const headerProbe = new TextDecoder("latin1").decode(bytes.subarray(0, maxHeaderScan));
  const endMarker = "end_header";
  const markerPos = headerProbe.indexOf(endMarker);
  if (markerPos < 0) {
    throw new Error(`Invalid PLY file "${name}": missing end_header.`);
  }
  let dataStart = markerPos + endMarker.length;
  if (bytes[dataStart] === 13 && bytes[dataStart + 1] === 10) dataStart += 2;
  else if (bytes[dataStart] === 10 || bytes[dataStart] === 13) dataStart += 1;

  const headerLines = headerProbe
    .slice(0, markerPos)
    .split(/\r?\n/)
    .map((l) => l.trim())
    .filter(Boolean);

  let format: "ascii" | "binary_little_endian" | "binary_big_endian" = "ascii";
  interface PlyProp {
    name: string;
    isList: boolean;
    countType?: string;
    itemType: string;
  }
  interface PlyElement {
    name: string;
    count: number;
    props: PlyProp[];
  }
  const elements: PlyElement[] = [];
  let currentEl: PlyElement | null = null;

  for (const line of headerLines) {
    const parts = line.split(/\s+/);
    if (parts[0] === "format") {
      if (parts[1] === "binary_little_endian") format = "binary_little_endian";
      else if (parts[1] === "binary_big_endian") format = "binary_big_endian";
      else format = "ascii";
    } else if (parts[0] === "element") {
      currentEl = { name: parts[1], count: Number(parts[2]) || 0, props: [] };
      elements.push(currentEl);
    } else if (parts[0] === "property" && currentEl) {
      if (parts[1] === "list") {
        currentEl.props.push({
          name: parts[4] ?? "vertex_indices",
          isList: true,
          countType: parts[2],
          itemType: parts[3],
        });
      } else {
        currentEl.props.push({
          name: parts[2],
          isList: false,
          itemType: parts[1],
        });
      }
    }
  }

  const vertexEl = elements.find((e) => e.name === "vertex");
  if (!vertexEl || vertexEl.count <= 0) {
    throw new Error(`PLY "${name}" contains no vertices.`);
  }
  const faceEl = elements.find((e) => e.name === "face");
  const propNames = new Set(vertexEl.props.map((p) => p.name));
  const hasSplatProps =
    propNames.has("scale_0") || propNames.has("rot_0") || propNames.has("f_dc_0") || propNames.has("opacity");
  const isSplat = hasSplatProps || !faceEl || faceEl.count === 0;

  const verts = new Float32Array(vertexEl.count * 3);
  const splats: RawSplatPoint[] = [];
  const faceIndices: number[] = [];

  if (format === "ascii") {
    const bodyText = new TextDecoder().decode(bytes.subarray(dataStart));
    const lines = bodyText.split(/\r?\n/);
    let lineCursor = 0;
    const nextNonEmpty = (): string[] | null => {
      while (lineCursor < lines.length) {
        const t = lines[lineCursor++].trim();
        if (t.length > 0) return t.split(/\s+/);
      }
      return null;
    };

    const idxMap = new Map<string, number>();
    vertexEl.props.forEach((p, idx) => idxMap.set(p.name, idx));
    const ix = idxMap.get("x") ?? 0;
    const iy = idxMap.get("y") ?? 1;
    const iz = idxMap.get("z") ?? 2;
    const isx = idxMap.get("scale_0");
    const isy = idxMap.get("scale_1");
    const isz = idxMap.get("scale_2");
    const ir0 = idxMap.get("rot_0");
    const ir1 = idxMap.get("rot_1");
    const ir2 = idxMap.get("rot_2");
    const ir3 = idxMap.get("rot_3");
    const iop = idxMap.get("opacity");

    for (const el of elements) {
      if (el === vertexEl) {
        for (let i = 0; i < el.count; i++) {
          const cols = nextNonEmpty();
          if (!cols) break;
          const x = Number(cols[ix]) || 0;
          const y = Number(cols[iy]) || 0;
          const z = Number(cols[iz]) || 0;
          verts[i * 3] = x;
          verts[i * 3 + 1] = y;
          verts[i * 3 + 2] = z;
          if (isSplat) {
            const rawOp = iop !== undefined ? Number(cols[iop]) : 2.0;
            const opacity = iop !== undefined ? 1 / (1 + Math.exp(-rawOp)) : 1.0;
            if (opacity >= 0.08) {
              splats.push({
                x,
                y,
                z,
                sx: isx !== undefined ? Math.exp(Number(cols[isx])) : 0,
                sy: isy !== undefined ? Math.exp(Number(cols[isy])) : 0,
                sz: isz !== undefined ? Math.exp(Number(cols[isz])) : 0,
                rw: ir0 !== undefined ? Number(cols[ir0]) : 1,
                rx: ir1 !== undefined ? Number(cols[ir1]) : 0,
                ry: ir2 !== undefined ? Number(cols[ir2]) : 0,
                rz: ir3 !== undefined ? Number(cols[ir3]) : 0,
                opacity,
              });
            }
          }
        }
      } else if (el === faceEl && !isSplat) {
        for (let i = 0; i < el.count; i++) {
          const cols = nextNonEmpty();
          if (!cols) break;
          const cnt = Number(cols[0]) || 0;
          if (cnt >= 3) {
            const v0 = Number(cols[1]) || 0;
            for (let k = 1; k < cnt - 1; k++) {
              faceIndices.push(v0, Number(cols[1 + k]) || 0, Number(cols[2 + k]) || 0);
            }
          }
        }
      } else {
        for (let i = 0; i < el.count; i++) nextNonEmpty();
      }
    }
  } else {
    const littleEndian = format === "binary_little_endian";
    const dv = new DataView(buffer);
    let cursor = dataStart;

    for (const el of elements) {
      if (el === vertexEl) {
        const propOffsets: Array<{ name: string; offset: number; type: string }> = [];
        let stride = 0;
        for (const p of el.props) {
          propOffsets.push({ name: p.name, offset: stride, type: p.itemType });
          stride += plyTypeByteSize(p.itemType);
        }
        const findP = (n: string) => propOffsets.find((p) => p.name === n);
        const px = findP("x");
        const py = findP("y");
        const pz = findP("z");
        const psx = findP("scale_0");
        const psy = findP("scale_1");
        const psz = findP("scale_2");
        const pr0 = findP("rot_0");
        const pr1 = findP("rot_1");
        const pr2 = findP("rot_2");
        const pr3 = findP("rot_3");
        const pop = findP("opacity");

        for (let i = 0; i < el.count && cursor + stride <= buffer.byteLength; i++) {
          const x = px ? readPlyScalar(dv, cursor + px.offset, px.type, littleEndian) : 0;
          const y = py ? readPlyScalar(dv, cursor + py.offset, py.type, littleEndian) : 0;
          const z = pz ? readPlyScalar(dv, cursor + pz.offset, pz.type, littleEndian) : 0;
          verts[i * 3] = x;
          verts[i * 3 + 1] = y;
          verts[i * 3 + 2] = z;
          if (isSplat) {
            const rawOp = pop ? readPlyScalar(dv, cursor + pop.offset, pop.type, littleEndian) : 2.0;
            const opacity = pop ? 1 / (1 + Math.exp(-rawOp)) : 1.0;
            if (opacity >= 0.08) {
              splats.push({
                x,
                y,
                z,
                sx: psx ? Math.exp(readPlyScalar(dv, cursor + psx.offset, psx.type, littleEndian)) : 0,
                sy: psy ? Math.exp(readPlyScalar(dv, cursor + psy.offset, psy.type, littleEndian)) : 0,
                sz: psz ? Math.exp(readPlyScalar(dv, cursor + psz.offset, psz.type, littleEndian)) : 0,
                rw: pr0 ? readPlyScalar(dv, cursor + pr0.offset, pr0.type, littleEndian) : 1,
                rx: pr1 ? readPlyScalar(dv, cursor + pr1.offset, pr1.type, littleEndian) : 0,
                ry: pr2 ? readPlyScalar(dv, cursor + pr2.offset, pr2.type, littleEndian) : 0,
                rz: pr3 ? readPlyScalar(dv, cursor + pr3.offset, pr3.type, littleEndian) : 0,
                opacity,
              });
            }
          }
          cursor += stride;
        }
      } else if (el === faceEl && !isSplat) {
        for (let i = 0; i < el.count && cursor < buffer.byteLength; i++) {
          for (const p of el.props) {
            if (p.isList && p.countType) {
              const cnt = readPlyScalar(dv, cursor, p.countType, littleEndian);
              cursor += plyTypeByteSize(p.countType);
              const itemSize = plyTypeByteSize(p.itemType);
              const ring: number[] = [];
              for (let k = 0; k < cnt && cursor + itemSize <= buffer.byteLength; k++) {
                ring.push(readPlyScalar(dv, cursor, p.itemType, littleEndian));
                cursor += itemSize;
              }
              if (ring.length >= 3) {
                for (let k = 1; k < ring.length - 1; k++) {
                  faceIndices.push(ring[0], ring[k], ring[k + 1]);
                }
              }
            } else {
              cursor += plyTypeByteSize(p.itemType);
            }
          }
        }
      } else {
        for (let i = 0; i < el.count && cursor < buffer.byteLength; i++) {
          for (const p of el.props) {
            if (p.isList && p.countType) {
              const cnt = readPlyScalar(dv, cursor, p.countType, littleEndian);
              cursor += plyTypeByteSize(p.countType) + cnt * plyTypeByteSize(p.itemType);
            } else {
              cursor += plyTypeByteSize(p.itemType);
            }
          }
        }
      }
    }
  }

  if (isSplat) {
    const mesh = splatPointsToMicroQuadMesh(splats, name);
    return { mesh, isSplat: true, pointCount: vertexEl.count };
  }

  if (faceIndices.length < 3) {
    throw new Error(`PLY mesh "${name}" has no valid triangle faces.`);
  }
  return {
    mesh: normalizeMesh({
      name,
      positions: verts,
      indices: Uint32Array.from(faceIndices),
    }),
    isSplat: false,
    pointCount: vertexEl.count,
  };
}

/**
 * Parse standard 32-byte-per-splat `.splat` files (position 3×f32, scale 3×f32, RGBA 4×u8, quat 4×u8)
 * into an oriented 3D micro-quad TriangleMesh for optical hologram rasterization.
 */
export function parseSplatFile(
  buffer: ArrayBuffer,
  name = "scene.splat",
): { mesh: TriangleMesh; pointCount: number } {
  const SPLAT_STRIDE = 32;
  const pointCount = Math.floor(buffer.byteLength / SPLAT_STRIDE);
  if (pointCount <= 0) {
    throw new Error(`Invalid .splat file "${name}": expected multiples of 32 bytes.`);
  }
  const dv = new DataView(buffer);
  const points: RawSplatPoint[] = [];

  for (let i = 0; i < pointCount; i++) {
    const base = i * SPLAT_STRIDE;
    const alpha = dv.getUint8(base + 27) / 255;
    if (alpha < 0.08) continue;
    const x = dv.getFloat32(base, true);
    const y = dv.getFloat32(base + 4, true);
    const z = dv.getFloat32(base + 8, true);
    if (!Number.isFinite(x) || !Number.isFinite(y) || !Number.isFinite(z)) continue;
    const sx = dv.getFloat32(base + 12, true);
    const sy = dv.getFloat32(base + 16, true);
    const sz = dv.getFloat32(base + 20, true);
    const rw = (dv.getUint8(base + 28) - 128) / 128;
    const rx = (dv.getUint8(base + 29) - 128) / 128;
    const ry = (dv.getUint8(base + 30) - 128) / 128;
    const rz = (dv.getUint8(base + 31) - 128) / 128;
    points.push({ x, y, z, sx, sy, sz, rw, rx, ry, rz, opacity: alpha });
  }

  return {
    mesh: splatPointsToMicroQuadMesh(points, name),
    pointCount,
  };
}

/**
 * Build a true watertight 3D triangle heightfield relief mesh from any photo's luminance & alpha maps.
 */
export function buildDepthReliefMesh(
  luma: Float32Array,
  alpha: Float32Array,
  width: number,
  height: number,
  options: {
    reliefHeightMm: number;
    threshold: number;
    invert: boolean;
    smoothing: number;
  },
): TriangleMesh {
  const maxGrid = 112;
  const scale = Math.min(1, maxGrid / Math.max(1, width, height));
  const gw = Math.max(8, Math.round(width * scale));
  const gh = Math.max(8, Math.round(height * scale));
  const total = gw * gh;

  let hField = new Float32Array(total);
  const aField = new Float32Array(total);

  for (let y = 0; y < gh; y++) {
    const sy = Math.min(height - 1, Math.floor((y / gh) * height));
    for (let x = 0; x < gw; x++) {
      const sx = Math.min(width - 1, Math.floor((x / gw) * width));
      const srcIdx = sy * width + sx;
      const a = Math.max(0, Math.min(1, alpha[srcIdx] ?? 1));
      let l = Math.max(0, Math.min(1, luma[srcIdx] ?? 0));
      if (options.invert) l = 1 - l;
      aField[y * gw + x] = a;
      hField[y * gw + x] = a >= 0.08 && l >= options.threshold ? l : 0;
    }
  }

  const passes = Math.max(0, Math.min(8, Math.round(options.smoothing)));
  for (let p = 0; p < passes; p++) {
    const next = new Float32Array(total);
    for (let y = 0; y < gh; y++) {
      for (let x = 0; x < gw; x++) {
        let sum = 0;
        let wSum = 0;
        for (let dy = -1; dy <= 1; dy++) {
          const ny = y + dy;
          if (ny < 0 || ny >= gh) continue;
          for (let dx = -1; dx <= 1; dx++) {
            const nx = x + dx;
            if (nx < 0 || nx >= gw) continue;
            const wt = dx === 0 && dy === 0 ? 4 : dx === 0 || dy === 0 ? 2 : 1;
            sum += hField[ny * gw + nx] * wt;
            wSum += wt;
          }
        }
        next[y * gw + x] = wSum > 0 ? sum / wSum : 0;
      }
    }
    hField = next;
  }

  const reliefZ = Math.max(0.05, Math.min(1.5, options.reliefHeightMm / 8.0));
  const baseZ = -0.04;
  const aspectX = gw >= gh ? 1 : gw / gh;
  const aspectY = gh >= gw ? 1 : gh / gw;

  // Front vertices [0 .. total-1] and back cap vertices [total .. 2*total-1]
  const positions = new Float32Array(total * 6);
  for (let y = 0; y < gh; y++) {
    const ny = (1 - (2 * y) / Math.max(1, gh - 1)) * aspectY;
    for (let x = 0; x < gw; x++) {
      const nx = ((2 * x) / Math.max(1, gw - 1) - 1) * aspectX;
      const idx = y * gw + x;
      const z = hField[idx] * reliefZ;
      positions[idx * 3] = nx;
      positions[idx * 3 + 1] = ny;
      positions[idx * 3 + 2] = z;

      const backIdx = total + idx;
      positions[backIdx * 3] = nx;
      positions[backIdx * 3 + 1] = ny;
      positions[backIdx * 3 + 2] = baseZ;
    }
  }

  const active = new Uint8Array(total);
  for (let i = 0; i < total; i++) {
    if (aField[i] >= 0.08 && hField[i] > 0.015) active[i] = 1;
  }

  const indices: number[] = [];
  for (let y = 0; y < gh - 1; y++) {
    for (let x = 0; x < gw - 1; x++) {
      const i00 = y * gw + x;
      const i10 = i00 + 1;
      const i01 = i00 + gw;
      const i11 = i01 + 1;
      if (!active[i00] && !active[i10] && !active[i01] && !active[i11]) continue;

      // Top relief surface
      indices.push(i00, i01, i10, i10, i01, i11);
      // Back base surface
      indices.push(total + i00, total + i10, total + i01, total + i10, total + i11, total + i01);

      // Perimeter skirt walls on active boundary edges
      if (y === 0 || (!active[(y - 1) * gw + x] && !active[(y - 1) * gw + x + 1])) {
        indices.push(i00, i10, total + i10, i00, total + i10, total + i00);
      }
      if (y === gh - 2 || (!active[(y + 2) * gw + x] && !active[(y + 2) * gw + x + 1])) {
        indices.push(i01, total + i11, i11, i01, total + i01, total + i11);
      }
      if (x === 0 || (!active[y * gw + x - 1] && !active[(y + 1) * gw + x - 1])) {
        indices.push(i00, total + i01, i01, i00, total + i00, total + i01);
      }
      if (x === gw - 2 || (!active[y * gw + x + 2] && !active[(y + 1) * gw + x + 2])) {
        indices.push(i10, i11, total + i11, i10, total + i11, total + i10);
      }
    }
  }

  if (indices.length < 3) {
    throw new Error("Photo depth relief produced no visible surface above threshold.");
  }

  return normalizeMesh({
    name: "Photo Depth Relief",
    positions,
    indices: Uint32Array.from(indices),
  });
}

// ============================================================================
// 5. Mixtape Curator (MixtapeCurator.swift parity)
// ============================================================================

export type MixtapeCrateFolder = "Audio" | "Video" | "Images" | "3D" | "Extras";

export interface MixtapeCrateItem {
  title: string;
  detail: string;
}

export interface MixtapeCrateSpec {
  folder: MixtapeCrateFolder;
  items: MixtapeCrateItem[];
}

export interface MixtapeBlueprint {
  volumeName: string;
  subtitle: string;
  hero3DPrompt: string;
  centerShapeFallback: string;
  centerShape: ExtendedShapeId;
  topArcText: string;
  bottomArcText: string;
  recommendedAnimation: {
    preset: MotionPreset;
    frameCount: number;
  };
  linerNotesMarkdown: string;
  tracklistText: string;
  mediaCrates: MixtapeCrateSpec[];
}

export interface MixtapeCuratorPreset {
  id: string;
  label: string;
  themePrompt: string;
  blueprint: MixtapeBlueprint;
}

/** ISO-9660 d-character safe volume label (A-Z, 0-9, _, <= 32 chars) matching MixtapeCurator.isoSafeVolumeName. */
export function isoSafeVolumeName(raw: string): string {
  const folded = raw
    .normalize("NFKD")
    .replace(/[\u0300-\u036f]/g, "")
    .toUpperCase();
  let out = "";
  let lastUnderscore = false;
  for (const ch of folded) {
    if ((ch >= "A" && ch <= "Z") || (ch >= "0" && ch <= "9")) {
      out += ch;
      lastUnderscore = false;
    } else if (!lastUnderscore && out.length > 0) {
      out += "_";
      lastUnderscore = true;
    }
  }
  out = out.replace(/_+$/, "").slice(0, 32);
  return out.length > 0 ? out : "HOLODISC_MIXTAPE";
}

export const MIXTAPE_CURATOR_PRESETS: readonly MixtapeCuratorPreset[] = [
  {
    id: "tokyo-drive-98",
    label: "90s Tokyo Late-Night Drive",
    themePrompt:
      "90s Tokyo late-night drive mixtape — chrome koi sculpture, nostalgic synth tracks, glitch video loops",
    blueprint: {
      volumeName: "TOKYO_DRIVE_98",
      subtitle: "Midnight expressway synthwave & chrome reflections",
      hero3DPrompt: "Sculptural liquid chrome koi fish leaping in a tight arc, studio product render, no background",
      centerShapeFallback: "Crescent",
      centerShape: "crescent",
      topArcText: "TOKYO DRIVE · 1998",
      bottomArcText: "SHUTO EXPRESSWAY · VOL. 1",
      recommendedAnimation: { preset: "spin", frameCount: 4 },
      linerNotesMarkdown:
        "# TOKYO_DRIVE_98\n\n_Midnight expressway synthwave & chrome reflections_\n\nHold a single phone flashlight ~35° off the disc surface and tilt gently to watch the crescent emblem shimmer across the 405 nm Blu-ray diffraction band.",
      tracklistText:
        "01. Wangan Cruise — Rain on the Overpass (nostalgic city-pop)\n02. Shibuya FM — Neon Tollbooth (analog synth arps)\n03. Night Ferry — Chrome Reflection (dreamy fretless bass)\n04. 03:14 AM — Last Train Home (warm tape pad)",
      mediaCrates: [
        {
          folder: "Audio",
          items: [
            { title: "Lossless FLAC / WAV Masters", detail: "44.1 kHz / 24-bit city-pop & midnight synth cuts" },
            { title: "Side B Ambient Tape Loop", detail: "12-minute rain-soaked expressway field recording" },
          ],
        },
        {
          folder: "Video",
          items: [
            { title: "VHS Expressway Loop (1080p)", detail: "Seamless 30-second CRT glitch dashboard loop" },
          ],
        },
        {
          folder: "Images",
          items: [
            { title: "Jewel Case Booklet Scans", detail: "High-res 600 DPI Japanese obi strip & track insert" },
          ],
        },
        {
          folder: "3D",
          items: [{ title: "Chrome Koi Centerpiece (.glb)", detail: "Sculpted optical hologram master mesh" }],
        },
        {
          folder: "Extras",
          items: [{ title: "LINER_NOTES.md & TRACKLIST.txt", detail: "Archival metadata at disc root" }],
        },
      ],
    },
  },
  {
    id: "rooftop-disco",
    label: "Summer Rooftop Disco",
    themePrompt: "Summer rooftop disco — mirror-ball heart, Italo house, VHS sunset clips",
    blueprint: {
      volumeName: "ROOFTOP_DISCO_84",
      subtitle: "Mirror-ball skyline grooves & warm analog sunset",
      hero3DPrompt: "Faceted mirror-ball glass heart sculpture, crisp geometric planes, isolated on black",
      centerShapeFallback: "Heart",
      centerShape: "heart",
      topArcText: "ROOFTOP DISCO",
      bottomArcText: "ITALO SUNSET · SIDE A",
      recommendedAnimation: { preset: "pulse", frameCount: 4 },
      linerNotesMarkdown:
        "# ROOFTOP_DISCO_84\n\n_Mirror-ball skyline grooves & warm analog sunset_\n\nCatch a warm halogen or LED point source overhead and tilt left-to-right to pulse the mirror-ball heart across the golden spectrum.",
      tracklistText:
        "01. Skyline Terrace — Golden Hour Intro (warm Rhodes)\n02. Rimini Nights — Laser Boogie (Italo house)\n03. Velvet Strobe — Mirror Ball Heart (string disco)\n04. Dawn Chorus — Afterhours Dub (deep analog bass)",
      mediaCrates: [
        {
          folder: "Audio",
          items: [{ title: "12-Inch Club Edits", detail: "Extended 122 BPM disco & Italo house masters" }],
        },
        {
          folder: "Video",
          items: [{ title: "VHS Sunset Clips", detail: "Super-8 & VHS rooftop silhouette loops" }],
        },
        {
          folder: "Images",
          items: [{ title: "Polaroid Flyer Pack", detail: "Scanned club wristbands & sunset photography" }],
        },
        {
          folder: "3D",
          items: [{ title: "Mirror-Ball Heart (.obj)", detail: "Faceted low-poly heart sculpture" }],
        },
        {
          folder: "Extras",
          items: [{ title: "BPM Cue Sheet", detail: "DJ set notes & key signatures" }],
        },
      ],
    },
  },
  {
    id: "rainy-lofi",
    label: "Rainy-Day Lo-Fi Study Tape",
    themePrompt: "Rainy-day lo-fi study tape — ceramic crescent moon, jazzy beats, window rain loops",
    blueprint: {
      volumeName: "RAINY_STUDY_TAPE",
      subtitle: "Ceramic crescent, warm vinyl crackle & late-night jazz",
      hero3DPrompt: "Hand-thrown matte ceramic crescent moon sculpture, clean silhouette, no background",
      centerShapeFallback: "Crescent",
      centerShape: "crescent",
      topArcText: "RAINY STUDY TAPE",
      bottomArcText: "LO-FI BEATS · 405 NM",
      recommendedAnimation: { preset: "wave", frameCount: 4 },
      linerNotesMarkdown:
        "# RAINY_STUDY_TAPE\n\n_Ceramic crescent, warm vinyl crackle & late-night jazz_\n\nTilt gently under a desk lamp to watch the lunar crescent drift in soft emerald and cobalt diffraction tones.",
      tracklistText:
        "01. Windowpane — Drizzle on Glass (rhodes & rain)\n02. Library Desk — Warm Lamp Study (dusty boom-bap)\n03. Tea Steam — Ceramic Moon (upright bass jazz)\n04. Quiet Street — Midnight Loop (tape hiss outro)",
      mediaCrates: [
        {
          folder: "Audio",
          items: [{ title: "Continuous 45-Min Study Mix", detail: "Gapless jazzhop beats + stem tracks" }],
        },
        {
          folder: "Video",
          items: [{ title: "Window Rain Loops", detail: "1080p looping raindrop bokeh study visuals" }],
        },
        {
          folder: "Images",
          items: [{ title: "Ink Wash Cover Art", detail: "Minimal monochrome study sketches" }],
        },
        {
          folder: "3D",
          items: [{ title: "Ceramic Crescent (.stl)", detail: "Printable & holographic moon sculpture" }],
        },
        {
          folder: "Extras",
          items: [{ title: "Pomodoro Timer Presets", detail: "Study session notes & liner essay" }],
        },
      ],
    },
  },
  {
    id: "y2k-cyber-rave",
    label: "Y2K Cyber Rave",
    themePrompt: "Y2K cyber rave — liquid chrome lightning bolt, breakbeats, CRT visualizers",
    blueprint: {
      volumeName: "Y2K_CYBER_RAVE",
      subtitle: "Liquid chrome breakbeats & high-voltage CRT optics",
      hero3DPrompt: "Liquid chrome Y2K tribal lightning bolt emblem, razor-sharp bevels, studio lighting",
      centerShapeFallback: "Lightning Bolt",
      centerShape: "lightningBolt",
      topArcText: "Y2K CYBER RAVE",
      bottomArcText: "HIGH VOLTAGE · 2000",
      recommendedAnimation: { preset: "spin", frameCount: 4 },
      linerNotesMarkdown:
        "# Y2K_CYBER_RAVE\n\n_Liquid chrome breakbeats & high-voltage CRT optics_\n\nShine a crisp white LED directly onto the data surface and rock the disc to fire the spinning chrome bolt.",
      tracklistText:
        "01. Boot Sequence — 140 BPM Amen (liquid breakbeat)\n02. Chrome Wireframe — Acid Tunnel (303 rave)\n03. Phosphor Burn — CRT Overload (jungle breaks)\n04. Millennia — Hyperdrive Outro (trance arpeggio)",
      mediaCrates: [
        {
          folder: "Audio",
          items: [{ title: "Uncompressed Breakbeat Stems", detail: "140–165 BPM club mixes & drum loops" }],
        },
        {
          folder: "Video",
          items: [{ title: "CRT Oscilloscope Visualizers", detail: "60 fps reactive vector shader renders" }],
        },
        {
          folder: "Images",
          items: [{ title: "Chrome Y2K Sticker Sheet", detail: "Print-ready vector emblem pack" }],
        },
        {
          folder: "3D",
          items: [{ title: "Chrome Lightning Bolt (.glb)", detail: "Hero centerpiece sculpture" }],
        },
        {
          folder: "Extras",
          items: [{ title: "Tracker Modules (.xm / .it)", detail: "Original demoscene project files" }],
        },
      ],
    },
  },
  {
    id: "desert-roadtrip",
    label: "Desert Road-Trip Folk",
    themePrompt: "Desert road-trip folk — carved crystal, slide guitar, super-8 highways",
    blueprint: {
      volumeName: "DESERT_HIGHWAY_77",
      subtitle: "Sun-bleached slide guitar, canyon quartz & super-8 dust",
      hero3DPrompt: "Carved raw desert quartz crystal cluster, faceted geometric spires, no background",
      centerShapeFallback: "Crystal",
      centerShape: "crystal",
      topArcText: "DESERT HIGHWAY",
      bottomArcText: "SUPER-8 FOLK · VOL. 1",
      recommendedAnimation: { preset: "turn3D", frameCount: 4 },
      linerNotesMarkdown:
        "# DESERT_HIGHWAY_77\n\n_Sun-bleached slide guitar, canyon quartz & super-8 dust_\n\nHold the disc in direct sunlight or under a focused flashlight to turn the faceted quartz crystal across warm gold and turquoise angles.",
      tracklistText:
        "01. Red Mesa — Dawn Ignition (pedal steel & acoustic)\n02. Route 66 — Heat Shimmer (fingerpicked folk)\n03. Joshua Tree — Quartz Starlight (harmonica ballad)\n04. Canyon Echo — Campfire Fade (tape reverb)",
      mediaCrates: [
        {
          folder: "Audio",
          items: [{ title: "Acoustic Tape Sessions", detail: "24-bit analog stereo masters" }],
        },
        {
          folder: "Video",
          items: [{ title: "Super-8 Highway Reels", detail: "4K overscanned Kodak film transfers" }],
        },
        {
          folder: "Images",
          items: [{ title: "35mm Canyon Contact Sheets", detail: "Desert road photography archive" }],
        },
        {
          folder: "3D",
          items: [{ title: "Desert Quartz Crystal (.obj)", detail: "Faceted centerpiece mesh" }],
        },
        {
          folder: "Extras",
          items: [{ title: "Route Map & Guitar Tabs", detail: "Chord charts & milepost diary" }],
        },
      ],
    },
  },
];

/**
 * Deterministically generate a structured MixtapeBlueprint from any user theme prompt
 * (matching MixtapeCurator.swift schema, volume label rules, shape fallback & crate folders).
 */
export function generateMixtapeBlueprint(themePrompt: string): MixtapeBlueprint {
  const trimmed = themePrompt.trim();
  const lower = trimmed.toLowerCase();

  // Check if the prompt closely matches one of the 5 curated macOS presets
  for (const preset of MIXTAPE_CURATOR_PRESETS) {
    if (
      lower === preset.themePrompt.toLowerCase() ||
      lower === preset.label.toLowerCase() ||
      lower.includes(preset.id.replace(/-/g, " "))
    ) {
      return preset.blueprint;
    }
  }

  // Extract keywords for intelligent offline blueprint synthesis
  const words = trimmed
    .replace(/[^a-zA-Z0-9\s-]/g, " ")
    .split(/\s+/)
    .filter((w) => w.length > 2 && !["the", "and", "for", "with", "mixtape", "disc", "tape"].includes(w.toLowerCase()));

  const headlineWords = words.slice(0, 3);
  const rawVolume = headlineWords.length > 0 ? headlineWords.join("_") : "HOLODISC_MIXTAPE";
  const volumeName = isoSafeVolumeName(rawVolume).slice(0, 24);
  const topArcText = (headlineWords.length > 0 ? headlineWords.join(" ") : "HOLODISC MIXTAPE")
    .toUpperCase()
    .slice(0, 24);
  const bottomArcText = `${volumeName.replace(/_/g, " ").slice(0, 14)} · VOL. 1`.slice(0, 24);

  let centerShape: ExtendedShapeId = "star";
  let centerShapeFallback = "Star";
  let animPreset: MotionPreset = "spin";

  if (/bolt|lightning|rave|cyber|electric|punk|techno|hyper/.test(lower)) {
    centerShape = "lightningBolt";
    centerShapeFallback = "Lightning Bolt";
    animPreset = "spin";
  } else if (/heart|love|disco|romance|pop|soul|r&b|valentine/.test(lower)) {
    centerShape = "heart";
    centerShapeFallback = "Heart";
    animPreset = "pulse";
  } else if (/moon|night|rain|lofi|lo-fi|sleep|dream|chill|ambient|tokyo/.test(lower)) {
    centerShape = "crescent";
    centerShapeFallback = "Crescent";
    animPreset = "wave";
  } else if (/space|planet|saturn|cosmos|voyager|sci-fi|synth|orbit|galaxy/.test(lower)) {
    centerShape = "saturn";
    centerShapeFallback = "Saturn";
    animPreset = "orbit";
  } else if (/crystal|gem|quartz|desert|folk|ice|glass|prism|mineral/.test(lower)) {
    centerShape = "crystal";
    centerShapeFallback = "Crystal";
    animPreset = "turn3D";
  } else if (/vinyl|record|classic|jazz|seal|archive|club/.test(lower)) {
    centerShape = "sealRing";
    centerShapeFallback = "Seal Ring";
    animPreset = "spin";
  } else if (/torus|loop|ring|minimal|house|dub/.test(lower)) {
    centerShape = "torus";
    centerShapeFallback = "Torus";
    animPreset = "turn3D";
  }

  const subtitle = trimmed.length > 0
    ? trimmed.slice(0, 72)
    : "Custom optical BD-R holographic mixtape & media archive";

  return {
    volumeName,
    subtitle,
    hero3DPrompt: `Sculptural 3D ${centerShapeFallback.toLowerCase()} centerpiece inspired by ${subtitle}, clean geometric silhouette, isolated on black`,
    centerShapeFallback,
    centerShape,
    topArcText,
    bottomArcText,
    recommendedAnimation: { preset: animPreset, frameCount: 4 },
    linerNotesMarkdown: `# ${volumeName}\n\n_${subtitle}_\n\nShine a single white flashlight or phone LED ~35° off the data surface and tilt slowly to bring the ${centerShapeFallback.toLowerCase()} hologram to life.`,
    tracklistText: [
      `01. Opening Signal — ${topArcText} Intro (atmospheric)`,
      `02. Optical Drift — 405 nm Groove (main theme)`,
      `03. Deep Field — ${centerShapeFallback} Interlude (textured)`,
      `04. Closing Orbit — Late-Night Outro (warm fade)`,
    ].join("\n"),
    mediaCrates: [
      {
        folder: "Audio",
        items: [
          { title: "Lossless Track Masters", detail: "FLAC / WAV stereo mixtape sequence" },
          { title: "Bonus Instrumental / Dub", detail: "Alternate late-night studio cut" },
        ],
      },
      {
        folder: "Video",
        items: [{ title: "Looping Visualizers", detail: "1080p seamless mood clips & live visuals" }],
      },
      {
        folder: "Images",
        items: [{ title: "Cover & Liner Scans", detail: "High-resolution artwork & printable insert" }],
      },
      {
        folder: "3D",
        items: [{ title: `${centerShapeFallback} Master (.glb)`, detail: "Centerpiece holographic 3D mesh" }],
      },
      {
        folder: "Extras",
        items: [{ title: "LINER_NOTES.md & TRACKLIST.txt", detail: "Archival text files at disc root" }],
      },
    ],
  };
}

/** Build a ready-to-edit StudioDocument from a MixtapeBlueprint. */
export function createDocumentFromMixtapeBlueprint(blueprint: MixtapeBlueprint): StudioDocument {
  return baseStudioDocument({
    title: blueprint.volumeName,
    renderStyle: "stereoParallax3D",
    layers: [
      createExtendedShapeLayer(blueprint.centerShape, {
        name: `${blueprint.centerShapeFallback} Centerpiece`,
        radiusMm: 39.5,
        angleDeg: 270,
        scale: 10.5,
        yaw3DDeg: 18,
        pitch3DDeg: 16,
        depthScale: 0.9,
        zOffsetMm: 5,
        carrierPeriodUm: 1.12,
        spectralTint: "prismSolar",
      }),
      createCurvedTextLayer(blueprint.topArcText || blueprint.volumeName, {
        name: blueprint.topArcText || blueprint.volumeName,
        radiusMm: 51,
        angleDeg: 90,
        scale: 1,
        zOffsetMm: 4,
        curveAroundDisc: true,
        carrierPeriodUm: 1.04,
        spectralTint: "warmGold",
        text: {
          text: blueprint.topArcText || blueprint.volumeName,
          fontFamily: "Syne",
          fontStyle: "700",
          fontSizeMm: 5.2,
          trackingEm: 0.16,
          extrusionDepthMm: 0.55,
          flipForBottomArc: false,
        },
      }),
      createCurvedTextLayer(blueprint.bottomArcText || "HOLOGRAPHIC MIXTAPE", {
        name: blueprint.bottomArcText || "HOLOGRAPHIC MIXTAPE",
        radiusMm: 51.5,
        angleDeg: 270,
        scale: 1,
        zOffsetMm: 2,
        curveAroundDisc: true,
        carrierPeriodUm: 0.82,
        spectralTint: "prismNebula",
        text: {
          text: blueprint.bottomArcText || "HOLOGRAPHIC MIXTAPE",
          fontFamily: "Inter",
          fontStyle: "600",
          fontSizeMm: 3.3,
          trackingEm: 0.18,
          extrusionDepthMm: 0.45,
          flipForBottomArc: true,
        },
      }),
    ],
  });
}

// ============================================================================
// 6. Curated 80+ Google Fonts Catalog & Clean Stylesheet Loader
// ============================================================================

export type GoogleFontCategory = "Sans" | "Serif" | "Display" | "Mono" | "Handwriting";

export interface GoogleFontCatalogEntry {
  family: string;
  category: GoogleFontCategory;
  weights: readonly number[];
  recommended?: boolean;
  note?: string;
}

export const GOOGLE_FONTS_CATALOG: readonly GoogleFontCatalogEntry[] = [
  // Recommended Hologram Display & Geometric Fonts (matching GoogleFontLibrary.swift)
  { family: "Syne", category: "Display", weights: [400, 600, 700, 800], recommended: true, note: "Sculptural wide" },
  { family: "Space Grotesk", category: "Sans", weights: [300, 400, 500, 600, 700], recommended: true, note: "Modern geometric" },
  { family: "Orbitron", category: "Display", weights: [400, 600, 700, 800, 900], recommended: true, note: "Optical sci-fi" },
  { family: "Unbounded", category: "Display", weights: [400, 600, 700, 800, 900], recommended: true, note: "Bold circular arc" },
  { family: "Outfit", category: "Sans", weights: [300, 400, 600, 700, 800], recommended: true, note: "Clean geometric" },
  { family: "Bricolage Grotesque", category: "Sans", weights: [400, 600, 700, 800], recommended: true, note: "Expressive grotesk" },
  { family: "Archivo Black", category: "Display", weights: [400], recommended: true, note: "Ultra-crisp relief" },
  { family: "Bebas Neue", category: "Display", weights: [400], recommended: true, note: "Tall rim display" },
  { family: "Cinzel", category: "Serif", weights: [400, 600, 700, 800], recommended: true, note: "Engraved Roman" },
  { family: "Playfair Display", category: "Serif", weights: [400, 600, 700, 800], recommended: true, note: "Editorial serif" },
  { family: "JetBrains Mono", category: "Mono", weights: [400, 600, 700, 800], recommended: true, note: "Technical mono" },

  // Sans (22 additional)
  { family: "Inter", category: "Sans", weights: [300, 400, 500, 600, 700, 800] },
  { family: "Montserrat", category: "Sans", weights: [300, 400, 600, 700, 800] },
  { family: "Plus Jakarta Sans", category: "Sans", weights: [400, 500, 600, 700, 800] },
  { family: "DM Sans", category: "Sans", weights: [400, 500, 700] },
  { family: "Sora", category: "Sans", weights: [400, 600, 700, 800] },
  { family: "Chakra Petch", category: "Sans", weights: [400, 600, 700] },
  { family: "Syncopate", category: "Sans", weights: [400, 700] },
  { family: "Michroma", category: "Sans", weights: [400] },
  { family: "Poppins", category: "Sans", weights: [300, 400, 600, 700, 800] },
  { family: "Manrope", category: "Sans", weights: [400, 500, 600, 700, 800] },
  { family: "Urbanist", category: "Sans", weights: [400, 600, 700, 800] },
  { family: "Work Sans", category: "Sans", weights: [400, 600, 700, 800] },
  { family: "Rubik", category: "Sans", weights: [400, 500, 700, 800] },
  { family: "Raleway", category: "Sans", weights: [400, 600, 700, 800] },
  { family: "Barlow", category: "Sans", weights: [400, 600, 700, 800] },
  { family: "Barlow Condensed", category: "Sans", weights: [400, 600, 700] },
  { family: "Oswald", category: "Sans", weights: [400, 500, 600, 700] },
  { family: "Lexend", category: "Sans", weights: [400, 600, 700] },
  { family: "Figtree", category: "Sans", weights: [400, 600, 700, 800] },
  { family: "Geist", category: "Sans", weights: [400, 500, 600, 700] },
  { family: "IBM Plex Sans", category: "Sans", weights: [400, 500, 600, 700] },
  { family: "Exo 2", category: "Sans", weights: [400, 600, 700, 800] },

  // Serif (15 additional)
  { family: "Cormorant Garamond", category: "Serif", weights: [400, 600, 700] },
  { family: "Fraunces", category: "Serif", weights: [400, 600, 700, 800] },
  { family: "Instrument Serif", category: "Serif", weights: [400] },
  { family: "Bodoni Moda", category: "Serif", weights: [400, 600, 700, 800] },
  { family: "DM Serif Display", category: "Serif", weights: [400] },
  { family: "Libre Baskerville", category: "Serif", weights: [400, 700] },
  { family: "Merriweather", category: "Serif", weights: [400, 700, 900] },
  { family: "Lora", category: "Serif", weights: [400, 600, 700] },
  { family: "Crimson Pro", category: "Serif", weights: [400, 600, 700] },
  { family: "EB Garamond", category: "Serif", weights: [400, 600, 700] },
  { family: "Spectral", category: "Serif", weights: [400, 600, 700] },
  { family: "Newsreader", category: "Serif", weights: [400, 600, 700] },
  { family: "Yeseva One", category: "Serif", weights: [400] },
  { family: "Abril Fatface", category: "Serif", weights: [400] },
  { family: "Marcellus", category: "Serif", weights: [400] },

  // Display (20 additional)
  { family: "Audiowide", category: "Display", weights: [400] },
  { family: "Righteous", category: "Display", weights: [400] },
  { family: "Monoton", category: "Display", weights: [400] },
  { family: "Silkscreen", category: "Display", weights: [400, 700] },
  { family: "Press Start 2P", category: "Display", weights: [400] },
  { family: "Rubik Mono One", category: "Display", weights: [400] },
  { family: "Anton", category: "Display", weights: [400] },
  { family: "Bungee", category: "Display", weights: [400] },
  { family: "Black Ops One", category: "Display", weights: [400] },
  { family: "Major Mono Display", category: "Display", weights: [400] },
  { family: "Megrim", category: "Display", weights: [400] },
  { family: "Poiret One", category: "Display", weights: [400] },
  { family: "Staatliches", category: "Display", weights: [400] },
  { family: "Russo One", category: "Display", weights: [400] },
  { family: "Teko", category: "Display", weights: [400, 600, 700] },
  { family: "Tourney", category: "Display", weights: [400, 600, 800] },
  { family: "Bangers", category: "Display", weights: [400] },
  { family: "Alfa Slab One", category: "Display", weights: [400] },
  { family: "Big Shoulders Display", category: "Display", weights: [600, 700, 800, 900] },
  { family: "Wallpoet", category: "Display", weights: [400] },

  // Mono (10 additional)
  { family: "Space Mono", category: "Mono", weights: [400, 700] },
  { family: "IBM Plex Mono", category: "Mono", weights: [400, 600, 700] },
  { family: "Fira Code", category: "Mono", weights: [400, 600, 700] },
  { family: "Source Code Pro", category: "Mono", weights: [400, 600, 700] },
  { family: "Roboto Mono", category: "Mono", weights: [400, 600, 700] },
  { family: "Inconsolata", category: "Mono", weights: [400, 600, 700] },
  { family: "VT323", category: "Mono", weights: [400] },
  { family: "Share Tech Mono", category: "Mono", weights: [400] },
  { family: "Red Hat Mono", category: "Mono", weights: [400, 600, 700] },
  { family: "Azeret Mono", category: "Mono", weights: [400, 600, 700] },

  // Handwriting (10 entries)
  { family: "Caveat", category: "Handwriting", weights: [400, 600, 700] },
  { family: "Pacifico", category: "Handwriting", weights: [400] },
  { family: "Dancing Script", category: "Handwriting", weights: [400, 600, 700] },
  { family: "Permanent Marker", category: "Handwriting", weights: [400] },
  { family: "Rock Salt", category: "Handwriting", weights: [400] },
  { family: "Satisfy", category: "Handwriting", weights: [400] },
  { family: "Great Vibes", category: "Handwriting", weights: [400] },
  { family: "Yellowtail", category: "Handwriting", weights: [400] },
  { family: "Shadows Into Light", category: "Handwriting", weights: [400] },
  { family: "Kaushan Script", category: "Handwriting", weights: [400] },
];

const LOADED_GOOGLE_FONTS = new Set<string>();
const INFLIGHT_GOOGLE_FONTS = new Map<string, Promise<void>>();

/**
 * Inject a Google Fonts CSS2 stylesheet link cleanly (deduplicated) and await font face readiness
 * so HTML5 Canvas text rasterization immediately uses the real Google Font.
 */
export function loadGoogleFont(family: string, weights?: readonly number[]): Promise<void> {
  const cleanFamily = family.trim();
  if (!cleanFamily || typeof document === "undefined") {
    return Promise.resolve();
  }
  if (LOADED_GOOGLE_FONTS.has(cleanFamily)) {
    return Promise.resolve();
  }
  const existing = INFLIGHT_GOOGLE_FONTS.get(cleanFamily);
  if (existing) return existing;

  const catalogEntry = GOOGLE_FONTS_CATALOG.find(
    (entry) => entry.family.toLowerCase() === cleanFamily.toLowerCase(),
  );
  const resolvedWeights =
    weights && weights.length > 0
      ? [...weights]
      : catalogEntry
        ? [...catalogEntry.weights]
        : [400, 600, 700];
  const uniqueWeights = Array.from(new Set(resolvedWeights)).sort((a, b) => a - b);

  const encodedFamily = encodeURIComponent(cleanFamily).replace(/%20/g, "+");
  const familySpec =
    uniqueWeights.length > 0
      ? `${encodedFamily}:wght@${uniqueWeights.join(";")}`
      : encodedFamily;
  const href = `https://fonts.googleapis.com/css2?family=${familySpec}&display=swap`;

  const promise = new Promise<void>((resolve) => {
    const selector = `link[data-holodisc-gfont="${cleanFamily.replace(/"/g, '\\"')}"]`;
    let link = document.head.querySelector<HTMLLinkElement>(selector);

    const finalize = () => {
      LOADED_GOOGLE_FONTS.add(cleanFamily);
      INFLIGHT_GOOGLE_FONTS.delete(cleanFamily);
      if (document.fonts && typeof document.fonts.load === "function") {
        const weightSample = uniqueWeights.includes(600)
          ? 600
          : uniqueWeights.includes(700)
            ? 700
            : uniqueWeights[0] ?? 400;
        Promise.race([
          document.fonts.load(`${weightSample} 24px "${cleanFamily}"`),
          new Promise<void>((r) => setTimeout(r, 1500)),
        ])
          .then(() => resolve())
          .catch(() => resolve());
      } else {
        resolve();
      }
    };

    if (link) {
      finalize();
      return;
    }

    link = document.createElement("link");
    link.rel = "stylesheet";
    link.href = href;
    link.setAttribute("data-holodisc-gfont", cleanFamily);
    link.onload = () => finalize();
    link.onerror = () => {
      INFLIGHT_GOOGLE_FONTS.delete(cleanFamily);
      resolve();
    };
    document.head.appendChild(link);
  });

  INFLIGHT_GOOGLE_FONTS.set(cleanFamily, promise);
  return promise;
}
