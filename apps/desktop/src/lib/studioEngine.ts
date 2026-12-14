/**
 * Multi-layer optical hologram composition engine for HoloDisc Desktop Studio (Windows & Linux).
 *
 * Supports:
 * - 7 built-in 3D procedural shapes (star, crystal, torus, heart, crescent, saturn, cubeCrystal)
 * - Custom .OBJ and ASCII/binary .STL 3D mesh import (+ macOS HDM1 decoded via Rust)
 * - Curved 3D text (top/bottom arc, font family, font weight, tracking, curve strength)
 * - 2D Image / SVG artwork relief (PNG, JPG, WebP, SVG)
 * - Ring & Full-Disc Cover placement + 6 symmetry modes (none, mirrorX, mirrorY, quad, radial, kaleidoscope)
 * - Multi-layer composite output as a canonical MultiviewField ready for both preview and ISO encoding
 */

import { CD_CALIBRATION_SPOKE } from "@holodisc/optical/cd";
import { solveGratingCell } from "@holodisc/optical/gratingSolver";
import {
  ANGULAR_BLUR_WARNING_VIEWS,
  GLINT_ACCEPTANCE_DU,
  lobeGeometry,
  modelMesh,
  normalizeMesh,
  parseObjMesh,
  type Mesh,
  type MultiviewField,
} from "@holodisc/optical/multiview";
import { INNER_RADIUS_MM, OUTER_RADIUS_MM } from "@holodisc/optical/params";
import {
  animationFrameCount,
  animationFrameDocument,
  buildExtendedShapeMesh,
  FULL_BAND_VIEW_ANGLES_DEG,
  fullBandEyeResponse,
  type IlluminantKind,
  type AnimationConfig,
  type AnimationMode,
  type ImportedFlipbookFrame,
} from "./opticalParity";
import {
  MACOS_STEREO_PARALLAX_GAIN,
  buildSmoothTorusMesh,
  placedInstances,
  extrudeCurvedTextLayersMm,
  placeModelLayersMm,
  rasterizePlacedMeshesForView,
  sampleViewSurfaceToPolar,
  usesFullBandLighting,
  type PlacedMeshMm,
  type ProjectorStereoMode,
} from "./stereoProjector";
import {
  analyzeTileWallCoverage,
  buildTileRegistrationMesh,
  computeTileWallMetrics,
  isTileWallActive,
  slicePlacedMeshesForTile,
  tileCenterWallMm,
  tileEffectiveLight,
  tileLabel,
  type TileInfo,
} from "./tileWall";
import type {
  ShapeId,
  SpectralTint,
  StereoEyePreview,
  StereoViewPreset,
  StudioDocument,
  StudioLayer,
  TemplateId,
} from "./studioTypes";

export function nextLayerId(_prefix = "layer"): string {
  // Emit RFC-4122 UUIDs so Desktop `.holodisc` bundles open cleanly on macOS ProjectStore.
  // randomUUID is limited to secure contexts, which can exclude the Tauri custom protocol.
  if (typeof crypto !== "undefined" && typeof crypto.randomUUID === "function") {
    return crypto.randomUUID().toUpperCase();
  }
  const bytes = crypto.getRandomValues(new Uint8Array(16));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  const hex = Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
  return [hex.slice(0, 8), hex.slice(8, 12), hex.slice(12, 16), hex.slice(16, 20), hex.slice(20)]
    .join("-")
    .toUpperCase();
}

// ---------------------------------------------------------------------------
// Extended Procedural 3D Shapes + Binary/ASCII STL Parser
// ---------------------------------------------------------------------------

function heartMesh(): Mesh {
  const pos: number[] = [];
  const idx: number[] = [];
  const steps = 48;
  pos.push(0, -0.05, 0.34); // 0 front center
  pos.push(0, -0.05, -0.34); // 1 back center
  for (let i = 0; i < steps; i++) {
    const t = (i / steps) * Math.PI * 2;
    const x = (16 * Math.sin(t) ** 3) / 18;
    const y =
      (13 * Math.cos(t) - 5 * Math.cos(2 * t) - 2 * Math.cos(3 * t) - Math.cos(4 * t)) / 18;
    pos.push(x, y, 0.14);
  }
  for (let i = 0; i < steps; i++) {
    const t = (i / steps) * Math.PI * 2;
    const x = (16 * Math.sin(t) ** 3) / 18;
    const y =
      (13 * Math.cos(t) - 5 * Math.cos(2 * t) - 2 * Math.cos(3 * t) - Math.cos(4 * t)) / 18;
    pos.push(x, y, -0.14);
  }
  for (let i = 0; i < steps; i++) {
    const j = (i + 1) % steps;
    const fi = 2 + i;
    const fj = 2 + j;
    const bi = 2 + steps + i;
    const bj = 2 + steps + j;
    idx.push(0, fi, fj, 1, bj, bi, fi, bi, bj, fi, bj, fj);
  }
  return normalizeMesh({
    name: "Heart",
    positions: Float32Array.from(pos),
    indices: Uint32Array.from(idx),
  });
}

function crescentMesh(): Mesh {
  const pos: number[] = [];
  const idx: number[] = [];
  const steps = 40;
  const pts: Array<[number, number]> = [];
  for (let i = 0; i <= steps; i++) {
    const a = -Math.PI * 0.78 + (i / steps) * Math.PI * 1.56;
    pts.push([Math.cos(a), Math.sin(a)]);
  }
  for (let i = steps; i >= 0; i--) {
    const a = -Math.PI * 0.72 + (i / steps) * Math.PI * 1.44;
    pts.push([0.36 + 0.72 * Math.cos(a), 0.72 * Math.sin(a)]);
  }
  const n = pts.length;
  pos.push(-0.22, 0, 0.28);
  pos.push(-0.22, 0, -0.28);
  for (const [x, y] of pts) pos.push(x, y, 0.11);
  for (const [x, y] of pts) pos.push(x, y, -0.11);
  for (let i = 0; i < n; i++) {
    const j = (i + 1) % n;
    const fi = 2 + i;
    const fj = 2 + j;
    const bi = 2 + n + i;
    const bj = 2 + n + j;
    idx.push(0, fi, fj, 1, bj, bi, fi, bi, bj, fi, bj, fj);
  }
  return normalizeMesh({
    name: "Crescent",
    positions: Float32Array.from(pos),
    indices: Uint32Array.from(idx),
  });
}

function addBoxToArrays(
  pos: number[],
  idx: number[],
  cx: number,
  cy: number,
  cz: number,
  hx: number,
  hy: number,
  hz: number,
): void {
  const b = pos.length / 3;
  pos.push(
    cx - hx, cy - hy, cz - hz,
    cx + hx, cy - hy, cz - hz,
    cx + hx, cy + hy, cz - hz,
    cx - hx, cy + hy, cz - hz,
    cx - hx, cy - hy, cz + hz,
    cx + hx, cy - hy, cz + hz,
    cx + hx, cy + hy, cz + hz,
    cx - hx, cy + hy, cz + hz,
  );
  const faces = [
    [4, 5, 6, 7],
    [1, 0, 3, 2],
    [0, 1, 5, 4],
    [2, 3, 7, 6],
    [1, 2, 6, 5],
    [3, 0, 4, 7],
  ];
  for (const [a, c, d, e] of faces) {
    idx.push(b + a, b + c, b + d, b + a, b + d, b + e);
  }
}

function saturnMesh(): Mesh {
  const pos: number[] = [];
  const idx: number[] = [];
  // Central icosahedron-like sphere
  const rings = 10;
  const segs = 18;
  for (let r = 0; r <= rings; r++) {
    const phi = (r / rings) * Math.PI;
    for (let s = 0; s < segs; s++) {
      const th = (s / segs) * Math.PI * 2;
      const rad = 0.56;
      pos.push(rad * Math.sin(phi) * Math.cos(th), rad * Math.cos(phi), rad * Math.sin(phi) * Math.sin(th));
    }
  }
  for (let r = 0; r < rings; r++) {
    for (let s = 0; s < segs; s++) {
      const sn = (s + 1) % segs;
      const a = r * segs + s;
      const b = r * segs + sn;
      const c = (r + 1) * segs + sn;
      const d = (r + 1) * segs + s;
      idx.push(a, b, c, a, c, d);
    }
  }
  // Tilted ring band
  const ringSegs = 40;
  const ringBase = pos.length / 3;
  const tilt = 0.42;
  const ct = Math.cos(tilt);
  const st = Math.sin(tilt);
  for (let s = 0; s < ringSegs; s++) {
    const th = (s / ringSegs) * Math.PI * 2;
    const cx = Math.cos(th);
    const cz = Math.sin(th);
    for (const r of [0.76, 1.15]) {
      const x = r * cx;
      const y = 0;
      const z = r * cz;
      pos.push(x * ct - y * st, x * st + y * ct, z);
    }
  }
  for (let s = 0; s < ringSegs; s++) {
    const sn = (s + 1) % ringSegs;
    const i0 = ringBase + s * 2;
    const o0 = i0 + 1;
    const i1 = ringBase + sn * 2;
    const o1 = i1 + 1;
    idx.push(i0, o0, o1, i0, o1, i1);
  }
  return normalizeMesh({
    name: "Saturn",
    positions: Float32Array.from(pos),
    indices: Uint32Array.from(idx),
  });
}

function cubeCrystalMesh(): Mesh {
  const pos: number[] = [];
  const idx: number[] = [];
  const e = 0.88;
  const t = 0.085;
  // 12 open-frame cube edges
  for (const sy of [-e, e]) {
    for (const sz of [-e, e]) addBoxToArrays(pos, idx, 0, sy, sz, e + t, t, t);
  }
  for (const sx of [-e, e]) {
    for (const sz of [-e, e]) addBoxToArrays(pos, idx, sx, 0, sz, t, e + t, t);
  }
  for (const sx of [-e, e]) {
    for (const sy of [-e, e]) addBoxToArrays(pos, idx, sx, sy, 0, t, t, e + t);
  }
  // Inner floating octahedron crystal
  const cBase = pos.length / 3;
  const cr = 0.46;
  pos.push(0, cr, 0, 0, -cr, 0, cr, 0, 0, 0, 0, cr, -cr, 0, 0, 0, 0, -cr);
  for (let i = 0; i < 4; i++) {
    const a = cBase + 2 + i;
    const b = cBase + 2 + ((i + 1) % 4);
    idx.push(cBase, a, b, cBase + 1, b, a);
  }
  return normalizeMesh({
    name: "Cube & Crystal",
    positions: Float32Array.from(pos),
    indices: Uint32Array.from(idx),
  });
}

function sealRingMesh(): Mesh {
  const pos: number[] = [];
  const idx: number[] = [];
  const segs = 48;
  const rIn = 0.72;
  const rOut = 0.98;
  const hz = 0.12;
  for (let i = 0; i < segs; i++) {
    const a = (i / segs) * Math.PI * 2;
    const c = Math.cos(a), s = Math.sin(a);
    pos.push(rIn * c, rIn * s, hz, rOut * c, rOut * s, hz, rIn * c, rIn * s, -hz, rOut * c, rOut * s, -hz);
  }
  for (let i = 0; i < segs; i++) {
    const j = (i + 1) % segs;
    const a = i * 4, b = j * 4;
    idx.push(a, a + 1, b + 1, a, b + 1, b);
    idx.push(a + 2, b + 3, a + 3, a + 2, b + 2, b + 3);
    idx.push(a + 1, a + 3, b + 3, a + 1, b + 3, b + 1);
    idx.push(a, b + 2, a + 2, a, b, b + 2);
  }
  return normalizeMesh({
    name: "Seal Ring",
    positions: Float32Array.from(pos),
    indices: Uint32Array.from(idx),
  });
}

const SHAPE_CACHE = new Map<ShapeId, Mesh>();

export function getBuiltInShapeMesh(shape: ShapeId): Mesh {
  const cached = SHAPE_CACHE.get(shape);
  if (cached) return cached;
  let mesh: Mesh;
  if (shape === "torus") {
    mesh = buildSmoothTorusMesh();
  } else if (shape === "star" || shape === "crystal") {
    mesh = modelMesh(shape);
  } else if (shape === "heart") {
    mesh = heartMesh();
  } else if (shape === "crescent") {
    mesh = crescentMesh();
  } else if (shape === "saturn") {
    mesh = saturnMesh();
  } else if (shape === "sealRing") {
    mesh = sealRingMesh();
  } else if (shape === "cubeCrystal") {
    mesh = cubeCrystalMesh();
  } else {
    mesh = buildExtendedShapeMesh(shape);
  }
  SHAPE_CACHE.set(shape, mesh);
  return mesh;
}

/** Parse binary or ASCII STL into a normalized Mesh. */
export function parseStlMesh(buffer: ArrayBuffer, name = "model.stl"): Mesh {
  const bytes = new Uint8Array(buffer);
  if (bytes.length >= 84) {
    const dv = new DataView(buffer);
    const triCount = dv.getUint32(80, true);
    if (triCount > 0 && triCount <= 2_000_000 && 84 + triCount * 50 === bytes.length) {
      const positions = new Float32Array(triCount * 9);
      const indices = new Uint32Array(triCount * 3);
      for (let t = 0; t < triCount; t++) {
        const base = 84 + t * 50 + 12;
        for (let v = 0; v < 3; v++) {
          const vo = base + v * 12;
          const po = (t * 3 + v) * 3;
          positions[po] = dv.getFloat32(vo, true);
          positions[po + 1] = dv.getFloat32(vo + 4, true);
          positions[po + 2] = dv.getFloat32(vo + 8, true);
          indices[t * 3 + v] = t * 3 + v;
        }
      }
      return normalizeMesh({ name, positions, indices });
    }
  }
  // ASCII STL fallback
  const text = new TextDecoder().decode(bytes);
  const pos: number[] = [];
  const idx: number[] = [];
  for (const line of text.split(/\r?\n/)) {
    const trimmed = line.trim();
    if (trimmed.startsWith("vertex ")) {
      const parts = trimmed.split(/\s+/);
      if (parts.length >= 4) {
        const x = Number(parts[1]);
        const y = Number(parts[2]);
        const z = Number(parts[3]);
        if (Number.isFinite(x) && Number.isFinite(y) && Number.isFinite(z)) {
          idx.push(pos.length / 3);
          pos.push(x, y, z);
        }
      }
    }
  }
  if (idx.length < 3) {
    throw new Error(`Could not find triangles in STL file "${name}".`);
  }
  return normalizeMesh({
    name,
    positions: Float32Array.from(pos),
    indices: Uint32Array.from(idx),
  });
}

export function meshToObjText(mesh: Mesh & { normals?: Float32Array }): string {
  // String(-0) is "0", which changes HDM1 bytes even for a title-only edit.
  const component = (n: number) => Object.is(n, -0) ? "-0" : String(n);
  const lines: string[] = [];
  for (let i = 0; i < mesh.positions.length; i += 3) {
    lines.push(
      `v ${component(mesh.positions[i])} ${component(mesh.positions[i + 1])} ${component(mesh.positions[i + 2])}`,
    );
  }
  if (mesh.normals?.length === mesh.positions.length) {
    for (let i = 0; i < mesh.normals.length; i += 3) {
      lines.push(`vn ${component(mesh.normals[i])} ${component(mesh.normals[i + 1])} ${component(mesh.normals[i + 2])}`);
    }
  }
  for (let i = 0; i < mesh.indices.length; i += 3) {
    lines.push(`f ${mesh.indices[i] + 1} ${mesh.indices[i + 1] + 1} ${mesh.indices[i + 2] + 1}`);
  }
  return lines.join("\n");
}

export function parseMeshFile(fileName: string, buffer: ArrayBuffer): { mesh: Mesh; objText: string } {
  const lower = fileName.toLowerCase();
  if (lower.endsWith(".stl")) {
    const mesh = parseStlMesh(buffer, fileName);
    return { mesh, objText: meshToObjText(mesh) };
  }
  const text = new TextDecoder().decode(buffer);
  const mesh = parseObjMesh(text, fileName);
  return { mesh, objText: meshToObjText(mesh) };
}

/** Rasterize an uploaded PNG/JPG/WebP/SVG into a normalized luminance/alpha grid for 2D relief layers. */
export async function rasterizeImageDataUrl(
  dataUrl: string,
  maxSide = 256,
): Promise<{ width: number; height: number; luma: Uint8Array; alpha: Uint8Array }> {
  const img = await new Promise<HTMLImageElement>((resolve, reject) => {
    const el = new Image();
    el.onload = () => resolve(el);
    el.onerror = () => reject(new Error("Could not decode image artwork."));
    el.src = dataUrl;
  });
  const scale = Math.min(1, maxSide / Math.max(img.naturalWidth || maxSide, img.naturalHeight || maxSide));
  const width = Math.max(16, Math.round((img.naturalWidth || maxSide) * scale));
  const height = Math.max(16, Math.round((img.naturalHeight || maxSide) * scale));
  const canvas = document.createElement("canvas");
  canvas.width = width;
  canvas.height = height;
  const ctx = canvas.getContext("2d");
  if (!ctx) throw new Error("Canvas 2D unavailable.");
  ctx.clearRect(0, 0, width, height);
  ctx.drawImage(img, 0, 0, width, height);
  const px = ctx.getImageData(0, 0, width, height).data;
  const luma = new Uint8Array(width * height);
  const alpha = new Uint8Array(width * height);
  for (let i = 0; i < width * height; i++) {
    const r = px[i * 4];
    const g = px[i * 4 + 1];
    const b = px[i * 4 + 2];
    const a = px[i * 4 + 3];
    luma[i] = Math.round(0.299 * r + 0.587 * g + 0.114 * b);
    alpha[i] = a;
  }
  return { width, height, luma, alpha };
}

// ---------------------------------------------------------------------------
// Layer & Template Builders
// ---------------------------------------------------------------------------

export function createShapeLayer(shape: ShapeId, overrides: Partial<StudioLayer> = {}): StudioLayer {
  const labelMap: Record<ShapeId, string> = {
    star: "Star",
    crystal: "Crystal",
    torus: "Torus",
    heart: "Heart",
    crescent: "Crescent",
    saturn: "Saturn",
    cubeCrystal: "Cube & Crystal",
    sealRing: "Seal Ring",
    lightningBolt: "Lightning Bolt",
    tetrahedron: "Tetrahedron",
    cube: "Cube",
    octahedron: "Octahedron",
    dodecahedron: "Dodecahedron",
    icosahedron: "Icosahedron",
  };
  return {
    id: nextLayerId(),
    name: labelMap[shape],
    kind: "model3D",
    isVisible: true,
    fillMode: "ring",
    radiusMm: 41,
    angleDeg: 90,
    scale: 10,
    rotationDeg: 0,
    yaw3DDeg: 22,
    pitch3DDeg: 16,
    roll3DDeg: 0,
    depthScale: 1.0,
    zOffsetMm: 0,
    curveAroundDisc: false,
    curveStrength: 0,
    carrierPeriodUm: 1.19,
    spectralTint: "neutral",
    symmetryMode: "none",
    repeatCount: 1,
    symmetrySpacing: 1.0,
    coverZoom: 1.0,
    coverOffsetXMm: 0,
    coverOffsetYMm: 0,
    modelId: shape,
    ...overrides,
  };
}

export function createCurvedTextLayer(
  text = "HOLODISC · 2026",
  overrides: Partial<StudioLayer> = {},
): StudioLayer {
  return {
    id: nextLayerId(),
    name: text,
    kind: "curvedText3D",
    isVisible: true,
    fillMode: "ring",
    radiusMm: 50.5,
    angleDeg: 90,
    scale: 1,
    rotationDeg: 0,
    yaw3DDeg: 0,
    pitch3DDeg: 0,
    roll3DDeg: 0,
    depthScale: 1,
    zOffsetMm: 0.4,
    curveAroundDisc: true,
    curveStrength: 1.0,
    carrierPeriodUm: 1.19,
    spectralTint: "neutral",
    symmetryMode: "none",
    repeatCount: 1,
    symmetrySpacing: 1.0,
    coverZoom: 1.0,
    coverOffsetXMm: 0,
    coverOffsetYMm: 0,
    text: {
      text,
      fontFamily: "Segoe UI",
      fontStyle: "600",
      fontSizeMm: 5.0,
      trackingEm: 0.14,
      extrusionDepthMm: 0.6,
      bevelMm: 0.06,
      flipForBottomArc: false,
    },
    ...overrides,
  };
}

export function createDocumentFromTemplate(template: TemplateId): StudioDocument {
  const base: StudioDocument = {
    title: "HoloDisc Studio",
    format: "bdr",
    mediaPreset: "cmcmagBA5",
    renderStyle: "stereoParallax3D",
    stereoViewPreset: "continuousFullBand8",
    views: 8,
    lightElevationDeg: 35,
    lightAzimuthDeg: 225,
    spiralShearTrimDeg: 0,
    span: "full",
    layers: [],
  };

  switch (template) {
    case "starter":
      return {
        ...base,
        title: "HOLODISC",
        layers: [
          createCurvedTextLayer("HOLODISC · 2026", {
            radiusMm: 50.0,
            angleDeg: 90,
            zOffsetMm: 0,
            spectralTint: "neutral",
            text: {
              text: "HOLODISC · 2026",
              fontFamily: "Segoe UI",
              fontStyle: "700",
              fontSizeMm: 5.6,
              trackingEm: 0.14,
              extrusionDepthMm: 0.4,
              flipForBottomArc: false,
            },
          }),
          createShapeLayer("star", {
            radiusMm: 39.5,
            angleDeg: 270,
            scale: 12.2,
            yaw3DDeg: 0,
            pitch3DDeg: 0,
            spectralTint: "neutral",
          }),
        ],
      };
    case "stereo_showcase":
      return {
        ...base,
        title: "HOLODISC_STEREO_V2",
        layers: [
          createShapeLayer("cubeCrystal", {
            name: "3D Cube & Crystal",
            radiusMm: 41,
            angleDeg: 90,
            scale: 10.5,
            yaw3DDeg: 28,
            pitch3DDeg: 20,
            zOffsetMm: -4,
            spectralTint: "neutral",
          }),
          createCurvedTextLayer("STEREO DEPTH 3D", {
            radiusMm: 51.5,
            angleDeg: 270,
            spectralTint: "warmGold",
            text: {
              text: "STEREO DEPTH 3D",
              fontFamily: "Segoe UI",
              fontStyle: "600",
              fontSizeMm: 4.2,
              trackingEm: 0.18,
              extrusionDepthMm: 0.4,
              flipForBottomArc: true,
            },
          }),
        ],
      };
    case "rotating_3d":
      return {
        ...base,
        title: "HOLODISC_3D_TURNTABLE",
        renderStyle: "sculpted3D",
        layers: [
          createShapeLayer("crystal", {
            name: "6× Radial Crystals",
            radiusMm: 41,
            angleDeg: 90,
            scale: 9.2,
            symmetryMode: "radial",
            repeatCount: 6,
            spectralTint: "prismSolar",
          }),
        ],
      };
    case "calibration":
      return {
        ...base,
        title: "HOLODISC_CAL_V1",
        renderStyle: "crispHologram",
        layers: [
          createShapeLayer("star", {
            name: "12× Radial Reference",
            radiusMm: 41,
            angleDeg: 90,
            scale: 5.5,
            symmetryMode: "radial",
            repeatCount: 12,
            spectralTint: "neutral",
          }),
          createCurvedTextLayer("HOLODISC_CAL_V1", {
            radiusMm: 51,
            angleDeg: 90,
            text: {
              text: "HOLODISC_CAL_V1",
              fontFamily: "Consolas",
              fontStyle: "700",
              fontSizeMm: 3.8,
              trackingEm: 0.12,
              extrusionDepthMm: 0.3,
              flipForBottomArc: false,
            },
          }),
        ],
      };
    case "blank":
      return {
        ...base,
        title: "Untitled HoloDisc",
        layers: [],
      };
  }
}

// ---------------------------------------------------------------------------
// Multi-Layer Polar Field Composition
// ---------------------------------------------------------------------------



interface RasterizedModelGrid {
  brightness: Float32Array;
  depth: Float32Array;
}

function rasterizeModelToGrid(
  mesh: Mesh,
  size: number,
  yawDeg: number,
  pitchDeg: number,
  rollDeg: number,
  lightElevDeg: number,
  mirrorX: boolean,
  rasterScale: number,
): RasterizedModelGrid {
  const grid = new Float32Array(size * size);
  const zbuf = new Float32Array(size * size).fill(-1e9);

  const yaw = (yawDeg * Math.PI) / 180;
  const pitch = (pitchDeg * Math.PI) / 180;
  const roll = (rollDeg * Math.PI) / 180;
  const cy = Math.cos(yaw), sy = Math.sin(yaw);
  const cp = Math.cos(pitch), sp = Math.sin(pitch);
  const cr = Math.cos(roll), sr = Math.sin(roll);

  const el = (lightElevDeg * Math.PI) / 180;
  const lx = 0.45 * Math.cos(el);
  const ly = 0.55 * Math.cos(el);
  const lz = Math.sin(el);
  const lLen = Math.hypot(lx, ly, lz) || 1;
  const Lx = lx / lLen, Ly = ly / lLen, Lz = lz / lLen;

  const p = mesh.positions;
  const idx = mesh.indices;
  const xform = (i3: number): [number, number, number] => {
    let x = p[i3] * (mirrorX ? -1 : 1);
    let y = p[i3 + 1];
    let z = p[i3 + 2];
    // Yaw (Y)
    const x1 = x * cy + z * sy;
    const z1 = -x * sy + z * cy;
    // Pitch (X)
    const y2 = y * cp - z1 * sp;
    const z2 = y * sp + z1 * cp;
    // Roll (Z)
    const x3 = x1 * cr - y2 * sr;
    const y3 = x1 * sr + y2 * cr;
    return [x3, y3, z2];
  };

  const half = (size - 1) * 0.5;
  for (let t = 0; t < idx.length; t += 3) {
    const a = xform(idx[t] * 3);
    const b = xform(idx[t + 1] * 3);
    const c = xform(idx[t + 2] * 3);

    const e1x = b[0] - a[0], e1y = b[1] - a[1], e1z = b[2] - a[2];
    const e2x = c[0] - a[0], e2y = c[1] - a[1], e2z = c[2] - a[2];
    let nx = e1y * e2z - e1z * e2y;
    let ny = e1z * e2x - e1x * e2z;
    let nz = e1x * e2y - e1y * e2x;
    const nLen = Math.hypot(nx, ny, nz);
    if (nLen < 1e-8) continue;
    nx /= nLen; ny /= nLen; nz /= nLen;
    if (nz < 0) {
      nx = -nx; ny = -ny; nz = -nz;
    }

    const diff = Math.max(0, nx * Lx + ny * Ly + nz * Lz);
    const spec = Math.pow(Math.max(0, (nx * Lx + ny * Ly + (nz + 1) * 0.5 * Lz) / 1.2), 6);
    const shade = Math.min(1, 0.28 + 0.58 * diff + 0.32 * spec);

    const sx0 = (a[0] * rasterScale + 1) * half;
    const sy0 = (1 - a[1] * rasterScale) * half;
    const sx1 = (b[0] * rasterScale + 1) * half;
    const sy1 = (1 - b[1] * rasterScale) * half;
    const sx2 = (c[0] * rasterScale + 1) * half;
    const sy2 = (1 - c[1] * rasterScale) * half;

    const minX = Math.max(0, Math.floor(Math.min(sx0, sx1, sx2)));
    const maxX = Math.min(size - 1, Math.ceil(Math.max(sx0, sx1, sx2)));
    const minY = Math.max(0, Math.floor(Math.min(sy0, sy1, sy2)));
    const maxY = Math.min(size - 1, Math.ceil(Math.max(sy0, sy1, sy2)));

    const denom = (sy1 - sy2) * (sx0 - sx2) + (sx2 - sx1) * (sy0 - sy2);
    if (Math.abs(denom) < 1e-6) continue;
    const invD = 1 / denom;

    for (let py = minY; py <= maxY; py++) {
      for (let px = minX; px <= maxX; px++) {
        const w0 = ((sy1 - sy2) * (px - sx2) + (sx2 - sx1) * (py - sy2)) * invD;
        const w1 = ((sy2 - sy0) * (px - sx2) + (sx0 - sx2) * (py - sy2)) * invD;
        const w2 = 1 - w0 - w1;
        if (w0 < -1e-4 || w1 < -1e-4 || w2 < -1e-4) continue;
        const zz = w0 * a[2] + w1 * b[2] + w2 * c[2];
        const off = py * size + px;
        if (zz > zbuf[off]) {
          zbuf[off] = zz;
          grid[off] = shade;
        }
      }
    }
  }
  return { brightness: grid, depth: zbuf };
}

const TINT_HUE_BIAS: Record<SpectralTint, number> = {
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

export interface ComposedStudioField extends MultiviewField {
  tintMap: Uint8Array;
  depthMap: Float32Array;
}

export interface WallOverviewSurface {
  size: number;
  brightness: Float32Array;
  depth: Float32Array;
  tint: Uint8Array;
  tiles: TileInfo[];
}

/**
 * Render a single high-resolution cartesian master surface (`[-60, +60] mm` design space, no center
 * hub hole!) plus per-tile occupancy analysis for 60 fps multi-disc wall previews (up to 12×12).
 */
export function composeWallOverviewSurface(
  doc: StudioDocument,
  rasterSize = 448,
  staticStereo = true,
): WallOverviewSurface {
  const visible = doc.layers.filter((l) => l.isVisible);
  const modelMeshes = placeModelLayersMm(
    doc,
    (layer) => layer.customMesh ?? getBuiltInShapeMesh(layer.modelId ?? "star"),
  );
  const textMeshes = extrudeCurvedTextLayersMm(doc);
  const placed = [...modelMeshes, ...textMeshes];
  const surf = rasterizePlacedMeshesForView(
    placed,
    rasterSize,
    0,
    doc.lightElevationDeg,
    doc.lightAzimuthDeg,
    "uprightTopArc", 6, MACOS_STEREO_PARALLAX_GAIN, -1,
    staticStereo && usesFullBandLighting(doc),
  );
  const brightness = new Float32Array(surf.shade);
  const depth = new Float32Array(surf.depth);
  const tint = new Uint8Array(surf.tint);
  const has2D = visible.some((l) => l.kind === "design2D" && Boolean(l.imageAlpha));

  // Overlay any 2D bitmap layers onto the cartesian wall master surface
  if (has2D) {
    const half = rasterSize * 0.5;
    for (const layer of visible) {
      if (layer.kind !== "design2D" || !layer.imageAlpha || !layer.imageLuma || !layer.imageWidth || !layer.imageHeight) {
        continue;
      }
      const iw = layer.imageWidth;
      const ih = layer.imageHeight;
      const tintCode = TINT_HUE_BIAS[layer.spectralTint] ?? 0;
      const instances = placedInstances(layer);
      for (const inst of instances) {
        const rotRad = ((layer.rotationDeg + (inst.groupRotationDeg ?? 0)) * Math.PI) / 180;
        const cosR = Math.cos(-rotRad);
        const sinR = Math.sin(-rotRad);
        for (let py = 0; py < rasterSize; py++) {
          const yMm = ((half - (py + 0.5)) / half) * 60.0;
          const rowOff = py * rasterSize;
          for (let px = 0; px < rasterSize; px++) {
            const xMm = (((px + 0.5) - half) / half) * 60.0;
            let u: number;
            let v: number;
            if (layer.fillMode === "cover") {
              const halfSpan = 58.0 / Math.max(0.25, layer.coverZoom);
              const dx = xMm - layer.coverOffsetXMm;
              const dy = yMm - layer.coverOffsetYMm;
              const rx = dx * cosR - dy * sinR;
              const ry = dx * sinR + dy * cosR;
              u = (rx / halfSpan + 1) * 0.5;
              v = (1 - ry / halfSpan) * 0.5;
            } else {
              const ca = (inst.angleDeg * Math.PI) / 180;
              const dx = xMm - layer.radiusMm * Math.cos(ca);
              const dy = yMm - layer.radiusMm * Math.sin(ca);
              const rx = dx * cosR - dy * sinR;
              const ry = dx * sinR + dy * cosR;
              const s = Math.max(2, layer.scale);
              u = (rx / s + 1) * 0.5;
              v = (1 - ry / s) * 0.5;
            }
            if (inst.mirrorX) u = 1 - u;
            if (u < 0 || u >= 1 || v < 0 || v >= 1) continue;
            const gx = Math.min(iw - 1, Math.floor(u * iw));
            const gy = Math.min(ih - 1, Math.floor(v * ih));
            const idx2 = gy * iw + gx;
            const a = layer.imageAlpha[idx2] / 255;
            const rawL = layer.imageLuma[idx2] / 255;
            const l = layer.imageInvert ? 1 - rawL : rawL;
            const val = a * (0.25 + 0.75 * l);
            if (val > (layer.imageThreshold ?? 0.08)) {
              const off = rowOff + px;
              if (val >= brightness[off]) {
                brightness[off] = Math.min(1, val);
                tint[off] = tintCode;
                depth[off] = layer.zOffsetMm + l * (layer.imageReliefHeightMm ?? 3.0) * layer.depthScale;
              }
            }
          }
        }
      }
    }
  }

  const tiles = isTileWallActive(doc.tileGrid)
    ? analyzeTileWallCoverage(placed, has2D, doc.tileGrid)
    : [];

  return { size: rasterSize, brightness, depth, tint, tiles };
}

/**
 * Composite all visible layers of a StudioDocument onto a polar (r, θ) MultiviewField
 * with per-cell tint and depth telemetry for live HiDPI preview and real BD-R/DVD-R ISO encoding.
 * When `doc.tileGrid` is enabled (and `ignoreTileWall` is not set), slices the composition onto
 * the active (or overridden) tile with optional 12:00 registration marks and spotlight convergence.
 *
 * `viewTiltDeg` (default 0) renders the composition as seen from a horizontally tilted stereo view (live Stereo
 * L/R eye previews; Motion frames preview the etched frame doc via `composeStudioFramePreviewField` instead): it
 * is forwarded as `tauDeg` to `rasterizePlacedMeshesForView` for 3D models + 3D text (with the burn's
 * `doc.stereoProjection` axis), and 2D image / 2D curved-text layers get the matching `z·tan(τ)·1.6` parallax
 * shift along that same axis (+x̂ for Top Arc, the sector axis, or the clockwise tangent).
 */
export function composeStudioField(
  doc: StudioDocument,
  options: {
    radialBins?: number;
    angularBins?: number;
    rasterSize?: number;
    skipModels?: boolean;
    skipText?: boolean;
    tileOverride?: { col: number; row: number } | null;
    ignoreTileWall?: boolean;
    /** Horizontal stereo view tilt (deg) for live Stereo / Motion previews. 0 (default) = straight-on burn view. */
    viewTiltDeg?: number;
    /** Match sidewall lighting and local axes on the static BD stereo canvas. */
    staticStereo?: boolean;
    illuminant?: IlluminantKind;
  } = {},
): ComposedStudioField {
  const radialBins = options.radialBins ?? 96;
  const angularBins = options.angularBins ?? 384;
  const rMinMm = INNER_RADIUS_MM;
  const rMaxMm = OUTER_RADIUS_MM;
  const total = radialBins * angularBins;
  const brightness = new Float32Array(total);
  const tintMap = new Uint8Array(total);
  const depthMap = new Float32Array(total);
  const viewTiltDeg = clampViewTiltDeg(options.viewTiltDeg);
  // Same horizontal parallax gain as the 3D mesh rasterizer (`x + z·tan(τ)·1.6`), so 2D layers and 3D meshes
  // at the same height shift together. Exactly 0 for the straight-on view (burn/ISO path untouched).
  const parallaxGain =
    viewTiltDeg !== 0 ? Math.tan((viewTiltDeg * Math.PI) / 180) * MACOS_STEREO_PARALLAX_GAIN : 0;

  const visible = doc.layers.filter((l) => l.isVisible);
  const wallGrid = !options.ignoreTileWall && isTileWallActive(doc.tileGrid) ? doc.tileGrid : null;
  const tileCol = options.tileOverride?.col ?? wallGrid?.activeCol ?? 0;
  const tileRow = options.tileOverride?.row ?? wallGrid?.activeRow ?? 0;
  const tileMetrics = wallGrid ? computeTileWallMetrics(wallGrid) : null;
  const tileCenter = wallGrid ? tileCenterWallMm(wallGrid, tileCol, tileRow) : null;
  const effectiveLight = wallGrid
    ? tileEffectiveLight(wallGrid, tileCol, tileRow, doc.lightAzimuthDeg, doc.lightElevationDeg)
    : { lightAzimuthDeg: doc.lightAzimuthDeg, lightElevationDeg: doc.lightElevationDeg };
  const balanceSidewalls = (options.staticStereo ?? options.viewTiltDeg !== undefined) && usesFullBandLighting(doc);
  // Tilted previews of a 3D Stereo doc project along the same axis the burn uses for `doc.stereoProjection`
  // (opticalParity `buildOpticalLutPayload` → `projectStereoParallaxViews`, 6 sectors), so every radial copy
  // shows the eye view the disc encodes there. Tile Walls stay upright Top-Arc (`projectStereoParallaxViews`,
  // macOS `TileWall.prepareForActiveTile`). Keep the local lighting axis at zero tilt for full-band previews.
  const previewProjection: ProjectorStereoMode =
    (viewTiltDeg === 0 && !balanceSidewalls) || wallGrid || doc.renderStyle !== "stereoParallax3D"
      ? "uprightTopArc"
      : doc.stereoProjection === "tangential"
        ? "tangential"
        : doc.stereoProjection === "sector6"
          ? "sectorUpright"
          : "uprightTopArc";
  const PREVIEW_STEREO_SECTOR_COUNT = 6;
  // Per-angular-bin unit parallax axis for 2D layers (theta = ai / angularBins · 2π, as both 2D samplers use):
  // +x̂ (Top Arc), the 12:00-anchored sector axis (sin c, −cos c), or the clockwise tangent (sin θ, −cos θ).
  const axisX = new Float64Array(angularBins).fill(1);
  const axisY = new Float64Array(angularBins);
  if (previewProjection !== "uprightTopArc") {
    const sectorStep = (Math.PI * 2) / PREVIEW_STEREO_SECTOR_COUNT;
    for (let ai = 0; ai < angularBins; ai++) {
      const theta = (ai / angularBins) * Math.PI * 2;
      const c =
        previewProjection === "tangential"
          ? theta
          : Math.PI / 2 + Math.round((theta - Math.PI / 2) / sectorStep) * sectorStep;
      axisX[ai] = Math.sin(c);
      axisY[ai] = -Math.cos(c);
    }
  }

  // Keep the CD-R calibration raster aligned to its physical spoke dimensions.
  const isCdEtching = doc.format === "cdr700";
  // Smooth macOS-parity 3D triangle mesh rasterizer for all visible 3D model + 3D beveled curved text layers
  // (crease-aware smooth vertex normals, per-pixel GGX specular + Fresnel rim, 0.02 shadow floor,
  //  bendMeshOntoDiscArc, and anti-aliased 2x2 polar sampling).
  let rendered3DText = false;
  if (
    !isCdEtching &&
    !options.skipModels &&
    (visible.some((l) => l.kind === "model3D" || l.kind === "curvedText3D") || wallGrid)
  ) {
    const modelMeshes = placeModelLayersMm(
      doc,
      (layer) => layer.customMesh ?? getBuiltInShapeMesh(layer.modelId ?? "star"),
    );
    const textMeshes = extrudeCurvedTextLayersMm(doc);
    if (textMeshes.length > 0) rendered3DText = true;
    let placed = [...modelMeshes, ...textMeshes];
    if (wallGrid) {
      placed = slicePlacedMeshesForTile(placed, wallGrid, tileCol, tileRow);
      const regMesh = buildTileRegistrationMesh(tileLabel(tileCol, tileRow), wallGrid.registrationMarks);
      if (regMesh) placed.push(regMesh);
    }
    if (placed.length > 0) {
      const rasterSize = options.rasterSize ?? Math.max(320, Math.min(512, Math.round(radialBins * 1.6)));
      const cosTable = new Float64Array(angularBins);
      const sinTable = new Float64Array(angularBins);
      const twoPi = Math.PI * 2;
      for (let ai = 0; ai < angularBins; ai++) {
        const th = ((ai + 0.5) / angularBins) * twoPi;
        cosTable[ai] = Math.cos(th);
        sinTable[ai] = Math.sin(th);
      }
      const passes = balanceSidewalls && viewTiltDeg !== 0
        ? eyeMaskPasses(placed, viewTiltDeg, options.illuminant ?? "whiteFlashlight")
        : [{ viewIdx: -1, weight: 1 }];
      const dominant = passes.length > 1 ? new Float32Array(total) : null;
      for (const { viewIdx, weight } of passes) {
        const surf = rasterizePlacedMeshesForView(
          placed,
          rasterSize,
          viewTiltDeg,
          effectiveLight.lightElevationDeg,
          effectiveLight.lightAzimuthDeg,
          previewProjection,
          PREVIEW_STEREO_SECTOR_COUNT,
          MACOS_STEREO_PARALLAX_GAIN, viewIdx, balanceSidewalls,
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
        for (let i = 0; i < total; i++) {
          if (sampled.owner[i] === 255) continue;
          const contribution = sampled.brightness[i] * weight;
          brightness[i] += contribution;
          // The canvas can show just one tint and depth per cell.
          if (dominant && dominant[i] >= contribution) continue;
          if (dominant) dominant[i] = contribution;
          tintMap[i] = sampled.tint[i];
          depthMap[i] = sampled.depth[i];
        }
      }
    }
  }

  // Offscreen high-res disc raster canvas (512×512 mm-aligned) for curved text & crisp 2D stamping
  const discRes = 384;
  const discHalf = discRes / 2;
  const mmToPx = discHalf / 60.0;

  // Separate scratch canvas per layer so we preserve per-layer spectral tint & Z depth
  const textCanvas = typeof document !== "undefined" ? document.createElement("canvas") : null;
  if (textCanvas) {
    textCanvas.width = discRes;
    textCanvas.height = discRes;
  }

  for (const layer of visible) {
    if (layer.kind === "model3D" && (!isCdEtching || options.skipModels)) continue;
    if (layer.kind === "curvedText3D" && (rendered3DText || options.skipText)) continue;
    const tintCode = TINT_HUE_BIAS[layer.spectralTint] ?? 0;
    const instances = placedInstances(layer);

    if (layer.kind === "model3D") {
      const mesh = layer.customMesh ?? getBuiltInShapeMesh(layer.modelId ?? "star");
      const gridSize = layer.fillMode === "cover" ? 160 : 96;
      const rasterScale = layer.name === CD_CALIBRATION_SPOKE ? 1 : 0.92;
      const normalGrid = rasterizeModelToGrid(
        mesh,
        gridSize,
        layer.yaw3DDeg,
        layer.pitch3DDeg,
        layer.roll3DDeg,
        doc.lightElevationDeg,
        false,
        rasterScale,
      );
      let mirroredGrid: RasterizedModelGrid | null = null;

      for (const inst of instances) {
        const src = inst.mirrorX
          ? (mirroredGrid ??= rasterizeModelToGrid(
              mesh,
              gridSize,
              layer.yaw3DDeg,
              layer.pitch3DDeg,
              layer.roll3DDeg,
              doc.lightElevationDeg,
              true,
              rasterScale,
            ))
          : normalGrid;

        const rotRad = (layer.rotationDeg * Math.PI) / 180;
        const cosR = Math.cos(-rotRad);
        const sinR = Math.sin(-rotRad);

        for (let ri = 0; ri < radialBins; ri++) {
          const rMm = rMinMm + ((ri + 0.5) / radialBins) * (rMaxMm - rMinMm);
          for (let ai = 0; ai < angularBins; ai++) {
            // Standard math polar angle: 0° = +X (3:00), 90° = +Y (12:00)
            const theta = (ai / angularBins) * Math.PI * 2;
            const xMm = rMm * Math.cos(theta);
            const yMm = rMm * Math.sin(theta);

            let u: number;
            let v: number;
            if (layer.fillMode === "cover") {
              const halfSpan = 58.0 / Math.max(0.25, layer.coverZoom);
              const dx = xMm - layer.coverOffsetXMm;
              const dy = yMm - layer.coverOffsetYMm;
              const rx = dx * cosR - dy * sinR;
              const ry = dx * sinR + dy * cosR;
              u = (rx / halfSpan + 1) * 0.5;
              v = (1 - ry / halfSpan) * 0.5;
            } else {
              const ca = (inst.angleDeg * Math.PI) / 180;
              const cxMm = layer.radiusMm * Math.cos(ca);
              const cyMm = layer.radiusMm * Math.sin(ca);
              const dx = xMm - cxMm;
              const dy = yMm - cyMm;
              // Orient upright relative to disc top (90°) when near top/bottom, or radial for symmetry
              const orient = layer.symmetryMode === "radial" || layer.symmetryMode === "kaleidoscope"
                ? ca - Math.PI / 2 + rotRad
                : rotRad + (inst.groupRotationDeg ?? 0) * Math.PI / 180;
              const co = Math.cos(-orient);
              const so = Math.sin(-orient);
              const rx = dx * co - dy * so;
              const ry = dx * so + dy * co;
              const s = Math.max(2, layer.scale);
              u = (rx / s + 1) * 0.5;
              v = (1 - ry / s) * 0.5;
            }

            if (u < 0 || u >= 1 || v < 0 || v >= 1) continue;
            const gx = Math.min(gridSize - 1, Math.floor(u * gridSize));
            const gy = Math.min(gridSize - 1, Math.floor(v * gridSize));
            const gOff = gy * gridSize + gx;
            const val = src.brightness[gOff];
            if (val > 0.03) {
              const off = ri * angularBins + ai;
              const rawZ = src.depth[gOff];
              // True signed 3D elevation in mm straddling z = 0 (white-light binocular focus envelope)
              const zMm =
                layer.zOffsetMm +
                (Number.isFinite(rawZ) && rawZ > -1e8 ? rawZ * 5.2 * layer.depthScale : val * 3.0 * layer.depthScale);
              if (val >= brightness[off] || (brightness[off] > 0 && zMm > depthMap[off])) {
                brightness[off] = Math.min(1, Math.max(brightness[off], val));
                tintMap[off] = tintCode;
                depthMap[off] = zMm;
              }
            }
          }
        }
      }
    } else if (layer.kind === "curvedText3D" && layer.text && textCanvas) {
      const ctx = textCanvas.getContext("2d");
      if (!ctx) continue;
      const spec = layer.text;
      const text = spec.text.trim();
      if (!text) continue;

      ctx.clearRect(0, 0, discRes, discRes);
      ctx.fillStyle = "#ffffff";
      const weight = spec.fontStyle ?? "600";
      const fontPx = Math.max(6, spec.fontSizeMm * mmToPx);
      ctx.font = `${weight} ${fontPx}px "${spec.fontFamily}", "Segoe UI", sans-serif`;
      ctx.textAlign = "center";
      ctx.textBaseline = "middle";

      const chars = Array.from(text);
      const trackPx = fontPx * (spec.trackingEm ?? 0.12);
      const widths = chars.map((ch) => ctx.measureText(ch).width + trackPx);
      const totalWidth = widths.reduce((a, b) => a + b, 0) - trackPx;
      // Honor `arcSpanDeg` exactly like `extrudeCurvedTextLayersMm`: stretch the tangential reading axis so the
      // whole string spans `arcSpanDeg` of arc at the layer radius (glyph advances and glyph widths alike).
      const textWidthMm = Math.max(1, totalWidth / mmToPx);
      const arcXScale =
        spec.arcSpanDeg && spec.arcSpanDeg > 1
          ? (((spec.arcSpanDeg * Math.PI) / 180) * Math.max(12, layer.radiusMm)) / textWidthMm
          : 1.0;

      for (const inst of instances) {
        const flip = inst.flipArc ? !spec.flipForBottomArc : spec.flipForBottomArc;
        const rPx = layer.radiusMm * mmToPx;
        const centerRad = (inst.angleDeg * Math.PI) / 180;
        let cursor = -totalWidth * 0.5;

        for (let ci = 0; ci < chars.length; ci++) {
          const cw = widths[ci] - trackPx;
          const charCenter = arcXScale !== 1 ? (cursor + cw * 0.5) * arcXScale : cursor + cw * 0.5;
          cursor += widths[ci];

          if (layer.curveAroundDisc) {
            const dTheta = (charCenter / Math.max(12, rPx)) * Math.max(0, Math.min(1, layer.curveStrength));
            const theta = flip ? centerRad + dTheta : centerRad - dTheta;
            // Canvas Y is downward, math Y is upward
            const px = discHalf + rPx * Math.cos(theta);
            const py = discHalf - rPx * Math.sin(theta);
            const canvasRot = flip ? Math.PI * 1.5 - theta : Math.PI * 0.5 - theta;
            ctx.save();
            ctx.translate(px, py);
            ctx.rotate(canvasRot);
            if (arcXScale !== 1) ctx.scale(arcXScale, 1);
            ctx.fillText(chars[ci], 0, 0);
            ctx.restore();
          } else {
            ctx.save();
            ctx.translate(discHalf + rPx * Math.cos(centerRad), discHalf - rPx * Math.sin(centerRad));
            ctx.rotate(-(inst.groupRotationDeg ?? 0) * Math.PI / 180);
            ctx.translate(charCenter, 0);
            if (arcXScale !== 1) ctx.scale(arcXScale, 1);
            ctx.fillText(chars[ci], 0, 0);
            ctx.restore();
          }
        }
      }

      // Stereo / Motion preview parallax: the text face sits at `zOffsetMm + extrusionDepthMm`, so a view tilted
      // by τ sees it shifted by `z·tan(τ)·1.6` along the bin's projection axis (sampled from the opposite side).
      // 0 px for the straight-on burn view.
      const textShiftPx =
        parallaxGain !== 0 ? parallaxGain * (layer.zOffsetMm + (spec.extrusionDepthMm ?? 0.4)) * mmToPx : 0;
      const imgData = ctx.getImageData(0, 0, discRes, discRes).data;
      for (let ri = 0; ri < radialBins; ri++) {
        const rMm = rMinMm + ((ri + 0.5) / radialBins) * (rMaxMm - rMinMm);
        for (let ai = 0; ai < angularBins; ai++) {
          const theta = (ai / angularBins) * Math.PI * 2;
          const px = Math.round(discHalf + rMm * mmToPx * Math.cos(theta) - axisX[ai] * textShiftPx);
          const py = Math.round(discHalf - rMm * mmToPx * Math.sin(theta) + axisY[ai] * textShiftPx);
          if (px < 0 || px >= discRes || py < 0 || py >= discRes) continue;
          const alphaVal = imgData[(py * discRes + px) * 4 + 3] / 255;
          if (alphaVal > 0.12) {
            const off = ri * angularBins + ai;
            const v = Math.min(1, alphaVal * 0.96);
            if (v >= brightness[off]) {
              brightness[off] = v;
              tintMap[off] = tintCode;
              depthMap[off] = layer.zOffsetMm + (spec.extrusionDepthMm ?? 0.4);
            }
          }
        }
      }
    } else if (
      layer.kind === "design2D" &&
      layer.imageAlpha &&
      layer.imageLuma &&
      layer.imageWidth &&
      layer.imageHeight
    ) {
      const iw = layer.imageWidth;
      const ih = layer.imageHeight;
      const imageAlpha = layer.imageAlpha;
      const imageLuma = layer.imageLuma;
      const coverHalfSpan = 58.0 / Math.max(0.25, layer.coverZoom);
      const ringScale = Math.max(2, layer.scale);
      const threshold = layer.imageThreshold ?? 0.08;
      // Stereo / Motion preview parallax (only when `viewTiltDeg` ≠ 0): the texel seen at P on a view tilted by τ
      // sits at Q = P − ĥ·z(Q)·tan(τ)·1.6 (ĥ = the bin's projection axis). Start from the mid-relief height, then
      // refine once with the hit texel's own relief height so bright (raised) artwork shifts further than dark
      // (flat) artwork.
      const reliefSpanMm = (layer.imageReliefHeightMm ?? 3.0) * layer.depthScale;
      const midReliefZMm = layer.zOffsetMm + 0.5 * reliefSpanMm;

      for (const inst of instances) {
        const rotRad = ((layer.rotationDeg + (inst.groupRotationDeg ?? 0)) * Math.PI) / 180;
        const cosR = Math.cos(-rotRad);
        const sinR = Math.sin(-rotRad);
        const ca = (inst.angleDeg * Math.PI) / 180;
        const ringCenterX = layer.radiusMm * Math.cos(ca);
        const ringCenterY = layer.radiusMm * Math.sin(ca);
        /** Texel index of this layer instance at disc-local (x, y) mm, or −1 outside the artwork. */
        const texelAt = (localX: number, localY: number): number => {
          const xMm = tileMetrics && tileCenter ? (localX + tileCenter.cx) / tileMetrics.wallScale : localX;
          const yMm = tileMetrics && tileCenter ? (localY + tileCenter.cy) / tileMetrics.wallScale : localY;

          let u: number;
          let v: number;
          if (layer.fillMode === "cover") {
            const dx = xMm - layer.coverOffsetXMm;
            const dy = yMm - layer.coverOffsetYMm;
            const rx = dx * cosR - dy * sinR;
            const ry = dx * sinR + dy * cosR;
            u = (rx / coverHalfSpan + 1) * 0.5;
            v = (1 - ry / coverHalfSpan) * 0.5;
          } else {
            const dx = xMm - ringCenterX;
            const dy = yMm - ringCenterY;
            const rx = dx * cosR - dy * sinR;
            const ry = dx * sinR + dy * cosR;
            u = (rx / ringScale + 1) * 0.5;
            v = (1 - ry / ringScale) * 0.5;
          }
          if (inst.mirrorX) u = 1 - u;
          if (u < 0 || u >= 1 || v < 0 || v >= 1) return -1;
          const gx = Math.min(iw - 1, Math.floor(u * iw));
          const gy = Math.min(ih - 1, Math.floor(v * ih));
          return gy * iw + gx;
        };

        for (let ri = 0; ri < radialBins; ri++) {
          const rMm = rMinMm + ((ri + 0.5) / radialBins) * (rMaxMm - rMinMm);
          for (let ai = 0; ai < angularBins; ai++) {
            const theta = (ai / angularBins) * Math.PI * 2;
            const localX = rMm * Math.cos(theta);
            const localY = rMm * Math.sin(theta);

            let idx2: number;
            if (parallaxGain === 0) {
              idx2 = texelAt(localX, localY);
            } else {
              const hx = axisX[ai] * parallaxGain;
              const hy = axisY[ai] * parallaxGain;
              idx2 = texelAt(localX - hx * midReliefZMm, localY - hy * midReliefZMm);
              if (idx2 >= 0) {
                const rawL0 = imageLuma[idx2] / 255;
                const l0 = layer.imageInvert ? 1 - rawL0 : rawL0;
                const zRef = layer.zOffsetMm + l0 * reliefSpanMm;
                const refined = texelAt(localX - hx * zRef, localY - hy * zRef);
                if (refined >= 0 && imageAlpha[refined] > 0) idx2 = refined;
              }
            }
            if (idx2 < 0) continue;
            const a = imageAlpha[idx2] / 255;
            const rawL = imageLuma[idx2] / 255;
            const l = layer.imageInvert ? 1 - rawL : rawL;
            const val = a * (0.25 + 0.75 * l);
            if (val > threshold) {
              const off = ri * angularBins + ai;
              if (val >= brightness[off]) {
                brightness[off] = Math.min(1, val);
                tintMap[off] = tintCode;
                const reliefH = layer.imageReliefHeightMm ?? 3.0;
                depthMap[off] = layer.zOffsetMm + l * reliefH * layer.depthScale;
              }
            }
          }
        }
      }
    }
  }

  let darkCount = 0;
  let sumVal = 0;
  for (let i = 0; i < total; i++) {
    if (brightness[i] < 0.05) darkCount++;
    sumVal += brightness[i];
  }

  const cell = solveGratingCell({ targetPeriodUm: 1.19, brilliance: 1.0 });
  const lobes = lobeGeometry(doc.lightElevationDeg, cell.carrier.periodUm, 550);
  const views = Math.max(1, Math.round(doc.views));
  const binsPerView = Math.max(1, Math.floor(angularBins / views));
  const viewOfBin = new Uint16Array(angularBins);
  for (let ai = 0; ai < angularBins; ai++) {
    viewOfBin[ai] = Math.min(views - 1, Math.floor(ai / binsPerView));
  }
  const du = 0.55 / cell.carrier.periodUm;
  const glintWedgeDeg =
    (2 * Math.asin(Math.min(1, GLINT_ACCEPTANCE_DU / Math.max(du, 1e-6))) * 180) / Math.PI;
  const viewSlotDeg = 360 / views;

  return {
    views,
    radialBins,
    angularBins,
    binsPerView,
    rMinMm,
    rMaxMm,
    field: brightness,
    viewOfBin,
    cell,
    lobes,
    viewSlotDeg,
    glintWedgeDeg,
    crosstalk: glintWedgeDeg / viewSlotDeg,
    blurWarning: views > ANGULAR_BLUR_WARNING_VIEWS,
    darkFieldRatio: total > 0 ? darkCount / total : 1,
    meanCoverage: total > 0 ? sumVal / total : 0,
    tintMap,
    depthMap,
  };
}

// ---------------------------------------------------------------------------
// Live Stereo / Motion preview tilt + Mixtape media band (macOS DiscComposition parity)
// ---------------------------------------------------------------------------

/** Largest |view tilt| (deg) the preview composer accepts; keeps `tan(τ)` parallax finite. */
const MAX_PREVIEW_VIEW_TILT_DEG = 60;

/** Sanitize a view tilt: non-finite → 0, clamp to ±60°, fold −0 into +0 (straight-on stays byte-identical). */
function clampViewTiltDeg(tiltDeg: number | undefined): number {
  if (tiltDeg === undefined || !Number.isFinite(tiltDeg) || tiltDeg === 0) return 0;
  return Math.max(-MAX_PREVIEW_VIEW_TILT_DEG, Math.min(MAX_PREVIEW_VIEW_TILT_DEG, tiltDeg));
}

/**
 * Straight-on binocular eye half-angle (deg): 6.5 cm IPD at 35 cm, macOS
 * `GratingCodebook.straightOnEyeHalfAngleDeg` (5.3°).
 */
export const STEREO_EYE_HALF_ANGLE_DEG = 5.3;

// Keep one centroid pose per eye. Cache the two fixed responses for each light source.
interface EyeResponse { tilt: number; weights: number[] }
const eyeViews = new Map<IlluminantKind, { left: EyeResponse; right: EyeResponse }>();

function fullBandEyeViews(illuminant: IlluminantKind) {
  let views = eyeViews.get(illuminant);
  if (!views) {
    const response = (eyeDeg: number) => {
      const weights = fullBandEyeResponse(eyeDeg, illuminant);
      const tilt = weights.reduce((angle, w, i) => angle + w * FULL_BAND_VIEW_ANGLES_DEG[i], 0);
      return { tilt, weights };
    };
    views = { left: response(STEREO_EYE_HALF_ANGLE_DEG), right: response(-STEREO_EYE_HALF_ANGLE_DEG) };
    eyeViews.set(illuminant, views);
  }
  return views;
}

// Only views with different layer visibility need independent depth buffers. This
// lets an unmasked layer show through when the foreground is absent in one eye.
function eyeMaskPasses(placed: PlacedMeshMm[], tilt: number, light: IlluminantKind) {
  if (placed.every(mesh => mesh.stereoViewMask === 0xff)) return [{ viewIdx: -1, weight: 1 }];
  const { weights } = fullBandEyeViews(light)[tilt > 0 ? "left" : "right"];
  const passes: { viewIdx: number; weight: number }[] = [];
  let remaining = placed.reduce((bits, mesh) => bits | mesh.stereoViewMask, 0);
  for (let viewIdx = 0; viewIdx < weights.length; viewIdx++) {
    const bit = 1 << viewIdx;
    if (!(remaining & bit)) continue;
    let group = remaining;
    // Keep only views where every mesh agrees with this bit on visibility.
    for (const { stereoViewMask: mask } of placed) {
      group &= (mask & bit) ? mask : ~mask;
    }
    const weight = weights.reduce((sum, w, i) => sum + ((group & (1 << i)) ? w : 0), 0);
    if (weight > 0) passes.push({ viewIdx, weight });
    remaining &= ~group;
  }
  return passes;
}

/** Left Eye = positive projected tilt. Center stays on the design plane. */
export function stereoEyePreviewTiltDeg(
  eye: StereoEyePreview,
  preset?: StereoViewPreset | null,
  illuminant: IlluminantKind = "whiteFlashlight",
): number {
  if (eye === "center") return 0;
  const sign = eye === "left" ? 1 : -1;
  switch (preset) {
    case "continuousFullBand8": return fullBandEyeViews(illuminant)[eye].tilt;
    case "ultraBrightPair": return sign * 6;
    case "balancedStereo4": return sign * 4;
    case "narrowband532": return sign * 2;
    default: return sign * STEREO_EYE_HALF_ANGLE_DEG;
  }
}

/** Physical tilt range (deg) of the tilt-response model (macOS `TiltResponseModel.tiltRangeDeg`). */
const PREVIEW_TILT_RANGE_DEG: readonly [number, number] = [-25, 25];

/**
 * Preview tilt (deg) at the center of Motion frame `frameIndex` of `frameCount` (tilt flipbook window).
 *
 * Frames split the ±25° tilt range into equal windows symmetric around 0° — the same frame ↔ tilt mapping
 * the Desktop tilt scrubber uses (`frame = ⌊(tilt + 25) / 50 · frameCount⌋`), so each returned center maps
 * back onto its own frame. (macOS `TiltAnimationSolver.windowCentersDeg` uses log-grating windows inside the
 * broadband carrier band, −22.4°…+9.6°; no TS port of it is exported, and the Desktop preview keeps the
 * symmetric scrubber windows.) The live canvas shows the etched frame itself with `composeStudioFramePreviewField`.
 */
export function motionFramePreviewTiltDeg(frameIndex: number, frameCount: number): number {
  const count = Math.max(1, Math.round(Number.isFinite(frameCount) ? frameCount : 1));
  const index = Math.max(0, Math.min(count - 1, Math.round(Number.isFinite(frameIndex) ? frameIndex : 0)));
  const [lo, hi] = PREVIEW_TILT_RANGE_DEG;
  const center = lo + ((hi - lo) * (index + 0.5)) / count;
  return Math.abs(center) < 1e-9 ? 0 : center;
}

/**
 * Options accepted by `composeStudioPreviewField` and `composeStudioFramePreviewField` (same bin defaults as
 * `composeStudioField`).
 */
export interface StudioPreviewFieldOptions {
  radialBins?: number;
  angularBins?: number;
}

/**
 * Preview compositions for the most recent document object only, keyed by rounded tilt (or Motion frame) + bins.
 * One slot, not a per-document WeakMap: App keeps up to 30 undo + 30 redo documents alive, and a per-document
 * cache would pin ~2 MB per 240×960 composition (up to 16 each) for every one of them.
 */
let previewFieldCache: { doc: StudioDocument; entries: Map<string, ComposedStudioField> } | null = null;
/** Max cached preview compositions for the current document (16 Motion frames, or 3 stereo eyes + scrubbing). */
const PREVIEW_FIELD_CACHE_LIMIT = 16;

/**
 * The cached preview composition of `doc` under `key`, or `compose()` stored under `key`. A new document object
 * (edit, undo, redo, load) drops the previous document's compositions so undo/redo history pins none of them;
 * within one document the least recently used entry is evicted first.
 */
function cachedPreviewField(
  doc: StudioDocument,
  key: string,
  compose: () => ComposedStudioField,
): ComposedStudioField {
  let slot = previewFieldCache;
  if (!slot || slot.doc !== doc) {
    slot = { doc, entries: new Map() };
    previewFieldCache = slot;
  }
  const entries = slot.entries;
  const cached = entries.get(key);
  if (cached) {
    // Refresh recency (Map iteration order = insertion order).
    entries.delete(key);
    entries.set(key, cached);
    return cached;
  }
  const composed = compose();
  entries.set(key, composed);
  while (entries.size > PREVIEW_FIELD_CACHE_LIMIT) {
    const oldest = entries.keys().next();
    if (oldest.done) break;
    entries.delete(oldest.value);
  }
  return composed;
}

/** Round a preview tilt to 0.1° symmetrically around 0 (so ±x share the same precision). */
function roundPreviewTiltDeg(tiltDeg: number): number {
  const clamped = clampViewTiltDeg(tiltDeg);
  if (clamped === 0) return 0;
  const rounded = (Math.sign(clamped) * Math.round(Math.abs(clamped) * 10)) / 10;
  return rounded === 0 ? 0 : rounded;
}

/**
 * Use the same lighting mode as the encoder and round preview tilt to 0.1°. Cache the latest document
 * by tilt, bins, stereo mode and illuminant (max 16 entries, least recently used evicted first), so
 * toggling stereo eyes is cheap while undo/redo history documents keep no preview compositions alive.
 * Returns the base (straight-on) composition when `viewTiltDeg` is 0.
 */
export function composeStudioPreviewField(
  doc: StudioDocument,
  viewTiltDeg: number,
  options: StudioPreviewFieldOptions & { mode?: AnimationMode; illuminant?: IlluminantKind } = {},
): ComposedStudioField {
  const radialBins = options.radialBins ?? 96;
  const angularBins = options.angularBins ?? 384;
  const staticStereo = (options.mode ?? "static3D") === "static3D";
  const illuminant = options.illuminant ?? "whiteFlashlight";
  const tilt = roundPreviewTiltDeg(viewTiltDeg);
  const key = `${tilt.toFixed(1)}|${radialBins}|${angularBins}|${staticStereo}|${illuminant}`;
  return cachedPreviewField(doc, key, () =>
    composeStudioField(doc, { radialBins, angularBins, viewTiltDeg: tilt, staticStereo, illuminant }),
  );
}

/** Identity token per imported flipbook frame list (0 = none), so a re-import changes the frame preview key. */
const FLIPBOOK_FRAMES_TOKENS = new WeakMap<readonly ImportedFlipbookFrame[], number>();
let flipbookFramesTokenSeq = 0;
function flipbookFramesToken(frames: readonly ImportedFlipbookFrame[] | undefined): number {
  if (!frames || frames.length === 0) return 0;
  let token = FLIPBOOK_FRAMES_TOKENS.get(frames);
  if (token === undefined) {
    token = ++flipbookFramesTokenSeq;
    FLIPBOOK_FRAMES_TOKENS.set(frames, token);
  }
  return token;
}

/**
 * Cached Motion tilt-flipbook frame preview: the straight-on composition of the document the encoder etches for
 * frame `frameIndex` (`animationFrameDocument`, exactly as `generateAnimationFrames` builds it), i.e. what macOS
 * shows in that frame's tilt window (`field.evaluated(atTiltDeg:)`, without the solver's quantization and
 * inter-frame crosstalk). Shares the single most-recent-document cache with `composeStudioPreviewField`. The key
 * holds only the animation settings that change the frames (mode, preset, frame count, flipbook layer, imported
 * frame list identity), so an illuminant change keeps the cached frames and a preset or import change does not.
 */
export function composeStudioFramePreviewField(
  doc: StudioDocument,
  animConfig: AnimationConfig,
  frameIndex: number,
  options: StudioPreviewFieldOptions = {},
): ComposedStudioField {
  const radialBins = options.radialBins ?? 96;
  const angularBins = options.angularBins ?? 384;
  const k = animationFrameCount(animConfig);
  const f = Math.max(0, Math.min(k - 1, Math.round(Number.isFinite(frameIndex) ? frameIndex : 0)));
  const key =
    `frame:${animConfig.mode}|${animConfig.preset ?? "-"}|${k}|${animConfig.flipbookLayerId ?? ""}|` +
    `${flipbookFramesToken(animConfig.importedFrames)}|${f}|${radialBins}|${angularBins}`;
  return cachedPreviewField(doc, key, () =>
    composeStudioField(animationFrameDocument(doc, animConfig, f), { radialBins, angularBins }),
  );
}

/** Minimal ISO plan shape needed to place the Mixtape data band (`IsoPlan` satisfies it). */
export interface MediaBandPlan {
  /** Physical radius span (mm) the written image covers. */
  coveredRadiusMm: [number, number];
  /** Physical radius span (mm) of the Mixtape media files, when the plan carries media. */
  mediaRegion?: { rStartMm: number; rEndMm: number } | null;
}

/**
 * Mixtape data band in field design radius (mm) for the live canvas, or null when the plan has
 * no media region. Mirrors macOS `DiscComposition.mediaDesignBand()` / `designRadius(physical:covered:directPhysical:)`:
 * `directPhysical` keeps the physical radius (1:1 Smart Trim); otherwise the covered band `[c0, c1]` maps linearly
 * onto the field design radius `[field.rMinMm, field.rMaxMm]`.
 */
export function mediaDesignBandMm(
  plan: MediaBandPlan | null | undefined,
  field: { rMinMm: number; rMaxMm: number },
  options: { directPhysical?: boolean } = {},
): [number, number] | null {
  const media = plan?.mediaRegion;
  if (!plan || !media) return null;
  const [c0, c1] = plan.coveredRadiusMm;
  const span = Math.max(c1 - c0, 1e-9);
  const toDesign = (physicalMm: number): number =>
    options.directPhysical
      ? physicalMm
      : field.rMinMm + ((physicalMm - c0) / span) * (field.rMaxMm - field.rMinMm);
  const lo = toDesign(media.rStartMm);
  const hi = toDesign(media.rEndMm);
  if (!Number.isFinite(lo) || !Number.isFinite(hi)) return null;
  return [Math.min(lo, hi), Math.max(lo, hi)];
}
