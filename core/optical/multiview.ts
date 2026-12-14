/**
 * Procedural meshes, OBJ import and the multi-view projection of a 3-D model
 * onto the disc's radial–azimuthal (r, θ) annulus.
 *
 * Layout: N views of the model, each rotated by 360°·v/N about its vertical
 * axis, occupy N equal azimuthal sectors. Image rows map to radius (top →
 * rMax), columns to azimuth within the sector. When the disc spins under a
 * fixed light, the glint wedge sweeps the sectors and the +1 order replays
 * the views as a rotating 3-D object; the −1 conjugate shows the sector
 * across the hub (θ + π) inverted.
 */
import { solveGratingCell, type GratingCell } from "./gratingSolver";
import { diffractOrder } from "./optics";
import { INNER_RADIUS_MM, OUTER_RADIUS_MM, TRACK_PITCH_UM } from "./params";

export interface Mesh {
  name: string;
  positions: Float32Array;
  indices: Uint32Array;
}

export type ModelId = "star" | "crystal" | "torus";

export const MODEL_LABELS: Record<ModelId, string> = {
  star: "Star #b3d",
  crystal: "Crystal",
  torus: "Torus",
};

/** Center on the bounding box and scale into the unit bounding sphere. */
export function normalizeMesh(mesh: Mesh): Mesh {
  const p = mesh.positions;
  const min = [Infinity, Infinity, Infinity];
  const max = [-Infinity, -Infinity, -Infinity];
  for (let i = 0; i < p.length; i += 3) {
    for (let k = 0; k < 3; k++) {
      min[k] = Math.min(min[k], p[i + k]);
      max[k] = Math.max(max[k], p[i + k]);
    }
  }
  const c = [0, 1, 2].map((k) => (min[k] + max[k]) / 2);
  let r = 0;
  for (let i = 0; i < p.length; i += 3) {
    r = Math.max(r, Math.hypot(p[i] - c[0], p[i + 1] - c[1], p[i + 2] - c[2]));
  }
  const s = r > 0 ? 1 / r : 1;
  const out = new Float32Array(p.length);
  for (let i = 0; i < p.length; i += 3) {
    for (let k = 0; k < 3; k++) out[i + k] = (p[i + k] - c[k]) * s;
  }
  return { name: mesh.name, positions: out, indices: mesh.indices };
}

/** Five-pointed bevelled star — homage to @chiu_hans' #b3d Star. */
export function starMesh(points = 5, outer = 1, inner = 0.42, rim = 0.12, peak = 0.34): Mesh {
  const pos: number[] = [];
  const idx: number[] = [];
  const n = points * 2;
  pos.push(0, 0, peak); // 0 front apex
  pos.push(0, 0, -peak); // 1 back apex
  for (let i = 0; i < n; i++) {
    const a = Math.PI / 2 + (i * Math.PI) / points;
    const rr = i % 2 === 0 ? outer : inner;
    pos.push(rr * Math.cos(a), rr * Math.sin(a), rim); // front rim 2 + i
  }
  for (let i = 0; i < n; i++) {
    const a = Math.PI / 2 + (i * Math.PI) / points;
    const rr = i % 2 === 0 ? outer : inner;
    pos.push(rr * Math.cos(a), rr * Math.sin(a), -rim); // back rim 2 + n + i
  }
  for (let i = 0; i < n; i++) {
    const j = (i + 1) % n;
    const fi = 2 + i;
    const fj = 2 + j;
    const bi = 2 + n + i;
    const bj = 2 + n + j;
    idx.push(0, fi, fj);
    idx.push(1, bj, bi);
    idx.push(fi, bi, bj, fi, bj, fj);
  }
  return normalizeMesh({ name: "star", positions: Float32Array.from(pos), indices: Uint32Array.from(idx) });
}

/** Faceted gem: table apex, crown, girdle and pavilion point. */
export function crystalMesh(facets = 8): Mesh {
  const pos: number[] = [0, 0.62, 0, 0, -1.15, 0];
  const idx: number[] = [];
  for (let i = 0; i < facets; i++) {
    const a = (i / facets) * Math.PI * 2;
    pos.push(0.55 * Math.cos(a), 0.38, 0.55 * Math.sin(a)); // crown 2 + i
  }
  for (let i = 0; i < facets; i++) {
    const a = ((i + 0.5) / facets) * Math.PI * 2;
    pos.push(0.92 * Math.cos(a), 0.05, 0.92 * Math.sin(a)); // girdle 2 + f + i
  }
  for (let i = 0; i < facets; i++) {
    const j = (i + 1) % facets;
    const ci = 2 + i;
    const cj = 2 + j;
    const gi = 2 + facets + i;
    const gPrev = 2 + facets + ((i + facets - 1) % facets);
    idx.push(0, cj, ci);
    idx.push(ci, cj, gi);
    idx.push(ci, gi, gPrev);
    idx.push(1, gPrev, gi);
  }
  return normalizeMesh({ name: "crystal", positions: Float32Array.from(pos), indices: Uint32Array.from(idx) });
}

/** Twisted torus with an elliptical cross-section rotating along the ring. */
export function torusMesh(segments = 72, sides = 18, major = 1, minor = 0.38, twist = 2): Mesh {
  const pos: number[] = [];
  const idx: number[] = [];
  for (let i = 0; i < segments; i++) {
    const u = (i / segments) * Math.PI * 2;
    const rot = (twist * u) / 2;
    for (let j = 0; j < sides; j++) {
      const v = (j / sides) * Math.PI * 2;
      const ex = minor * Math.cos(v);
      const ey = minor * 0.55 * Math.sin(v);
      const lx = ex * Math.cos(rot) - ey * Math.sin(rot);
      const ly = ex * Math.sin(rot) + ey * Math.cos(rot);
      const r = major + lx;
      pos.push(r * Math.cos(u), ly, r * Math.sin(u));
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
      idx.push(a, d, b, b, d, c);
    }
  }
  return normalizeMesh({ name: "torus", positions: Float32Array.from(pos), indices: Uint32Array.from(idx) });
}

export function modelMesh(id: ModelId): Mesh {
  if (id === "crystal") return crystalMesh();
  if (id === "torus") return torusMesh();
  return starMesh();
}

/** Every undirected edge is shared by exactly two triangles. */
export function isWatertight(mesh: Mesh): boolean {
  const edges = new Map<string, number>();
  const ix = mesh.indices;
  for (let t = 0; t < ix.length; t += 3) {
    for (let k = 0; k < 3; k++) {
      const a = ix[t + k];
      const b = ix[t + ((k + 1) % 3)];
      const key = a < b ? `${a}_${b}` : `${b}_${a}`;
      edges.set(key, (edges.get(key) ?? 0) + 1);
    }
  }
  for (const count of edges.values()) if (count !== 2) return false;
  return edges.size > 0;
}

/** Parse Wavefront OBJ `v` / `f` records (triangles, quads, n-gons, v/vt/vn, negative indices). */
export function parseObjMesh(
  objText: string, name = "obj", coordinates: "source" | "project" = "source",
): Mesh & { normals?: Float32Array } {
  const verts: number[] = [];
  const norms: number[] = [];
  const idx: number[] = [];
  for (const raw of objText.split(/\r?\n/)) {
    const line = raw.replace(/#.*/, "").trim();
    if (!line) continue;
    const parts = line.split(/\s+/);
    if (parts[0] === "v") {
      const [x, y, z] = parts.slice(1, 4).map(Number);
      if (![x, y, z].every(v => Number.isFinite(Math.fround(v)))) throw new Error(`invalid vertex: ${raw}`);
      verts.push(x, y, z);
    } else if (parts[0] === "vn") {
      const [nx, ny, nz] = parts.slice(1, 4).map(Number);
      if (![nx, ny, nz].every(v => Number.isFinite(Math.fround(v)))) throw new Error(`invalid normal: ${raw}`);
      norms.push(nx, ny, nz);
    } else if (parts[0] === "f") {
      if (parts.length < 4) throw new Error(`invalid face: ${raw}`);
      const count = verts.length / 3;
      const face = parts.slice(1).map((token) => {
        const rawIndex = token.split("/")[0];
        const v = Number(rawIndex);
        if (!/^[+-]?\d+$/.test(rawIndex) || !Number.isSafeInteger(v) || v === 0) throw new Error(`invalid face index: ${raw}`);
        const i = v < 0 ? count + v : v - 1;
        if (i < 0 || i >= count) throw new Error(`face index out of range: ${raw}`);
        return i;
      });
      for (let k = 1; k + 1 < face.length; k++) idx.push(face[0], face[k], face[k + 1]);
    }
  }
  if (!verts.length || !idx.length) throw new Error("OBJ has no faces");
  // Fitting an imported file is a one-time operation. A project mesh is already in
  // layer units and normalizing it again changes its size on the physical disc.
  const geometry = { name, positions: Float32Array.from(verts), indices: Uint32Array.from(idx) };
  const base = coordinates === "project" ? geometry : normalizeMesh(geometry);
  return norms.length === verts.length ? { ...base, normals: Float32Array.from(norms) } : base;
}

/* ------------------------------------------------------- Rasterizer ---- */

export interface ViewImage {
  width: number;
  height: number;
  /** Shaded coverage 0..1, row 0 at the top. */
  pixels: Float32Array;
  coverage: number;
}

/** Orthographic, z-buffered, Lambert-shaded render of the mesh rotated by yaw. */
export function renderView(mesh: Mesh, yawRad: number, width: number, height: number, pitchRad = 0.26): ViewImage {
  const p = mesh.positions;
  const count = p.length / 3;
  const proj = new Float32Array(count * 3);
  const cy = Math.cos(yawRad);
  const sy = Math.sin(yawRad);
  const cp = Math.cos(pitchRad);
  const sp = Math.sin(pitchRad);
  for (let i = 0; i < count; i++) {
    const x = p[i * 3];
    const y = p[i * 3 + 1];
    const z = p[i * 3 + 2];
    const x1 = cy * x + sy * z;
    const z1 = -sy * x + cy * z;
    const y2 = cp * y - sp * z1;
    const z2 = sp * y + cp * z1;
    proj[i * 3] = x1;
    proj[i * 3 + 1] = y2;
    proj[i * 3 + 2] = z2;
  }
  const pixels = new Float32Array(width * height);
  const depth = new Float32Array(width * height).fill(-Infinity);
  const light = [0.35, 0.6, 0.72];
  const ln = Math.hypot(light[0], light[1], light[2]);
  const toPx = (x: number) => ((x + 1.05) / 2.1) * (width - 1);
  const toPy = (y: number) => ((1.05 - y) / 2.1) * (height - 1);
  const ix = mesh.indices;
  for (let t = 0; t < ix.length; t += 3) {
    const a = ix[t] * 3;
    const b = ix[t + 1] * 3;
    const c = ix[t + 2] * 3;
    const ux = proj[b] - proj[a];
    const uy = proj[b + 1] - proj[a + 1];
    const uz = proj[b + 2] - proj[a + 2];
    const vx = proj[c] - proj[a];
    const vy = proj[c + 1] - proj[a + 1];
    const vz = proj[c + 2] - proj[a + 2];
    let nx = uy * vz - uz * vy;
    let ny = uz * vx - ux * vz;
    let nz = ux * vy - uy * vx;
    const nl = Math.hypot(nx, ny, nz) || 1;
    nx /= nl;
    ny /= nl;
    nz /= nl;
    if (nz < 0) {
      nx = -nx;
      ny = -ny;
      nz = -nz;
    }
    const shade = 0.22 + 0.78 * Math.max(0, (nx * light[0] + ny * light[1] + nz * light[2]) / ln);
    const x0 = toPx(proj[a]);
    const y0 = toPy(proj[a + 1]);
    const x1 = toPx(proj[b]);
    const y1 = toPy(proj[b + 1]);
    const x2 = toPx(proj[c]);
    const y2 = toPy(proj[c + 1]);
    const area = (x1 - x0) * (y2 - y0) - (x2 - x0) * (y1 - y0);
    if (Math.abs(area) < 1e-9) continue;
    const minX = Math.max(0, Math.floor(Math.min(x0, x1, x2)));
    const maxX = Math.min(width - 1, Math.ceil(Math.max(x0, x1, x2)));
    const minY = Math.max(0, Math.floor(Math.min(y0, y1, y2)));
    const maxY = Math.min(height - 1, Math.ceil(Math.max(y0, y1, y2)));
    for (let py = minY; py <= maxY; py++) {
      for (let px = minX; px <= maxX; px++) {
        const w0 = ((x1 - px) * (y2 - py) - (x2 - px) * (y1 - py)) / area;
        const w1 = ((x2 - px) * (y0 - py) - (x0 - px) * (y2 - py)) / area;
        const w2 = 1 - w0 - w1;
        if (w0 < -1e-6 || w1 < -1e-6 || w2 < -1e-6) continue;
        const z = w0 * proj[a + 2] + w1 * proj[b + 2] + w2 * proj[c + 2];
        const k = py * width + px;
        if (z > depth[k]) {
          depth[k] = z;
          pixels[k] = shade;
        }
      }
    }
  }
  let covered = 0;
  for (let i = 0; i < pixels.length; i++) if (pixels[i] > 0) covered++;
  return { width, height, pixels, coverage: covered / pixels.length };
}

/* ------------------------------------------------- Multi-view field ---- */

export interface MultiviewOptions {
  views: number;
  rMinMm?: number;
  rMaxMm?: number;
  radialBins?: number;
  /** Target azimuthal resolution (rounded to a multiple of `views`). */
  angularBins?: number;
  lightElevationDeg?: number;
  /** Desired tangential carrier period for bright cells (µm). */
  carrierPeriodUm?: number;
  /** 0..1 global brilliance applied to bright cells. */
  brilliance?: number;
  lambdaNm?: number;
}

export interface LobeGeometry {
  /** Polar angle of the order in air (deg) or null when trapped. */
  plusOneDeg: number | null;
  minusOneDeg: number | null;
  plusOneClass: string;
  minusOneClass: string;
  /** Angular span of the +1 rainbow from 400 to 700 nm (deg). */
  plusOneDispersionDeg: number;
  /** Separation between the +1 and −1 lobes (deg). */
  twinSeparationDeg: number | null;
  /** The −1 conjugate appears across the hub. */
  conjugateAzimuthOffsetDeg: 180;
}

export interface MultiviewField {
  views: number;
  radialBins: number;
  angularBins: number;
  binsPerView: number;
  rMinMm: number;
  rMaxMm: number;
  /** Brightness per (r, θ) cell, row-major: field[ri * angularBins + ai]; ri = 0 at rMin. */
  field: Float32Array;
  /** View index per angular bin. */
  viewOfBin: Uint16Array;
  cell: GratingCell;
  lobes: LobeGeometry;
  /** Angular slot per view (deg of disc rotation). */
  viewSlotDeg: number;
  /** Diffraction glint wedge width (deg). */
  glintWedgeDeg: number;
  /** Glint wedge divided by view slot; > 1 means neighbouring views blend. */
  crosstalk: number;
  blurWarning: boolean;
  /** Fraction of cells held in the TIR dark field. */
  darkFieldRatio: number;
  meanCoverage: number;
}

export const ANGULAR_BLUR_WARNING_VIEWS = 28;
/** Acceptance half-width in |Δu∥| set by pit-edge jitter and spot size. */
export const GLINT_ACCEPTANCE_DU = 0.055;

/**
 * +1 / −1 lobe geometry for a tangential carrier lit from `lightElevationDeg`.
 *
 * Both orders are diffracted from the *same* incident ray: u_d = u_i ± λ/Λ.
 * (Mirroring the incident ray for the −1 order would only mirror the +1 lobe,
 * making the twin separation zero for every carrier.) The twin separation is
 * the angle between the two lobes, measured through the disc normal; it is
 * null when either order does not escape the disc.
 */
export function lobeGeometry(lightElevationDeg: number, periodUm: number, lambdaNm = 550): LobeGeometry {
  const ui = -Math.cos((lightElevationDeg * Math.PI) / 180);
  const at = (lambda: number, order: number) =>
    diffractOrder([0, ui], lambda / 1000, TRACK_PITCH_UM, periodUm, 0, 0, order);
  const signed = (o: ReturnType<typeof diffractOrder>) =>
    o.polarDeg === null ? null : o.u[1] < 0 ? -o.polarDeg : o.polarDeg;
  const plus = at(lambdaNm, 1);
  const minus = at(lambdaNm, -1);
  const blue = at(400, 1);
  const red = at(700, 1);
  const sp = signed(plus);
  const sm = signed(minus);
  const sb = signed(blue);
  const sr = signed(red);
  return {
    plusOneDeg: plus.polarDeg,
    minusOneDeg: minus.polarDeg,
    plusOneClass: plus.class,
    minusOneClass: minus.class,
    plusOneDispersionDeg: sb !== null && sr !== null ? Math.abs(sr - sb) : 0,
    twinSeparationDeg: sp !== null && sm !== null ? Math.abs(sp - sm) : null,
    conjugateAzimuthOffsetDeg: 180,
  };
}

export function projectMultiviewField(mesh: Mesh, options: MultiviewOptions): MultiviewField {
  const views = Math.max(1, Math.round(options.views));
  const rMinMm = options.rMinMm ?? INNER_RADIUS_MM;
  const rMaxMm = options.rMaxMm ?? OUTER_RADIUS_MM;
  if (!(rMaxMm > rMinMm)) throw new RangeError("rMax must exceed rMin");
  const radialBins = options.radialBins ?? 160;
  const binsPerView = Math.max(4, Math.round((options.angularBins ?? 768) / views));
  const angularBins = binsPerView * views;
  const brilliance = options.brilliance ?? 1;
  const field = new Float32Array(radialBins * angularBins);
  const viewOfBin = new Uint16Array(angularBins);
  let coverage = 0;
  for (let v = 0; v < views; v++) {
    const img = renderView(mesh, (2 * Math.PI * v) / views, binsPerView, radialBins);
    coverage += img.coverage;
    for (let col = 0; col < binsPerView; col++) {
      const ai = v * binsPerView + col;
      viewOfBin[ai] = v;
      for (let row = 0; row < radialBins; row++) {
        const ri = radialBins - 1 - row;
        field[ri * angularBins + ai] = img.pixels[row * binsPerView + col] * brilliance;
      }
    }
  }
  let dark = 0;
  for (let i = 0; i < field.length; i++) if (field[i] < 0.05) dark++;
  const cell = solveGratingCell({ targetPeriodUm: options.carrierPeriodUm ?? 1.19, brilliance });
  const lobes = lobeGeometry(options.lightElevationDeg ?? 35, cell.carrier.periodUm, options.lambdaNm ?? 550);
  // Glint wedge width at the design |Δu| of the +1 order (λ/Λ at 550 nm).
  const du = 0.55 / cell.carrier.periodUm;
  const glintWedgeDeg = (2 * Math.asin(Math.min(1, GLINT_ACCEPTANCE_DU / Math.max(du, 1e-6))) * 180) / Math.PI;
  const viewSlotDeg = 360 / views;
  return {
    views,
    radialBins,
    angularBins,
    binsPerView,
    rMinMm,
    rMaxMm,
    field,
    viewOfBin,
    cell,
    lobes,
    viewSlotDeg,
    glintWedgeDeg,
    crosstalk: glintWedgeDeg / viewSlotDeg,
    blurWarning: views > ANGULAR_BLUR_WARNING_VIEWS,
    darkFieldRatio: dark / field.length,
    meanCoverage: coverage / views,
  };
}

/** Bilinear-free nearest lookup of the field at a disc point (θ in radians). */
export function sampleField(f: MultiviewField, radiusMm: number, thetaRad: number): number {
  if (radiusMm < f.rMinMm || radiusMm >= f.rMaxMm) return 0;
  const ri = Math.min(f.radialBins - 1, Math.floor(((radiusMm - f.rMinMm) / (f.rMaxMm - f.rMinMm)) * f.radialBins));
  const twoPi = 2 * Math.PI;
  const t = ((thetaRad % twoPi) + twoPi) % twoPi;
  const ai = Math.min(f.angularBins - 1, Math.floor((t / twoPi) * f.angularBins));
  return f.field[ri * f.angularBins + ai];
}
