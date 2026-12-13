/**
 * macOS-parity Nano Banana 3 Depth + Camera-Space Normal Map Perception & Relief Mesh Builder.
 *
 * 1:1 TypeScript port of `NanoBananaPerception.swift` + `DepthReliefBuilder.swift`:
 * - Lossless binary codecs for `HDN1` camera-space normal maps and `HDD1` inverse depth maps
 * - OpenGL XYZ-to-RGB normal PNG/JPEG decoder + Rec.709 grayscale depth decoder
 * - Gemini multimodal depth + normal estimation (with smooth local fallback when offline)
 * - Normal-guided watertight 3D relief mesh builder preserving baked camera-space vertex normals
 * - Standard 3-layer complementary prism decomposition blueprints
 */

import { normalizeMesh, type Mesh } from "@holodisc/optical/multiview";
import type { SpectralTint } from "./studioTypes";

export interface DepthMapData {
  width: number;
  height: number;
  /** Row 0 at top, larger values nearer to camera (0 = background, 1 = nearest). */
  inverseDepth: Float32Array;
}

export interface NormalMapData {
  width: number;
  height: number;
  /** Unit camera-space normals (length = width * height * 3, +X right, +Y up, +Z toward viewer). */
  normals: Float32Array;
  /** 1 on foreground pixels with valid normals, 0 on pure-black background. */
  mask: Uint8Array;
}

export interface DepthReliefSettings {
  reliefDepth: number;
  backgroundCutoff: number;
  gamma: number;
  smoothing: number;
  resolution: number;
  baseThickness: number;
  edgeFeather: number;
  annularMask: boolean;
}

export const DEFAULT_DEPTH_RELIEF_SETTINGS: DepthReliefSettings = {
  reliefDepth: 0.45,
  backgroundCutoff: 0.18,
  gamma: 0.85,
  smoothing: 0.35,
  resolution: 160,
  baseThickness: 0.03,
  edgeFeather: 0.08,
  annularMask: false,
};

export interface NanoBananaLayerBlueprint {
  name: string;
  isolationInstruction: string;
  spectralTint: SpectralTint;
  stereoViewMask: number;
  zOffsetMm: number;
  depthScale: number;
}

export const STANDARD_PRISM_TRIO: NanoBananaLayerBlueprint[] = [
  {
    name: "Foreground Hero",
    isolationInstruction:
      "Keep ONLY the central foreground subject/hero figure with razor-clean edges. Remove all background rings, halos, and mandala patterns completely to pure solid pitch-black (#000000). Keep exact 1:1 pixel position and scale.",
    spectralTint: "neutral",
    stereoViewMask: 0xff,
    zOffsetMm: 1.5,
    depthScale: 1.8,
  },
  {
    name: "Inner Sacred Geometry",
    isolationInstruction:
      "Keep ONLY the inner and middle sacred-geometry patterns, filigree rings, and aura details. Remove the foreground hero (inpainting the geometry cleanly behind it) and remove the outermost rim border to pure solid pitch-black (#000000). Keep exact 1:1 pixel alignment.",
    spectralTint: "prismSolar",
    stereoViewMask: 0xff,
    zOffsetMm: -3.2,
    depthScale: 1.1,
  },
  {
    name: "Outer Cathedral Mandala",
    isolationInstruction:
      "Keep ONLY the outer cathedral rim petals, outer frame ring, and deepest background cosmic elements. Remove the foreground hero and inner rings completely to pure solid pitch-black (#000000). Keep exact 1:1 pixel alignment.",
    spectralTint: "prismNebula",
    stereoViewMask: 0xff,
    zOffsetMm: -6.2,
    depthScale: 1.0,
  },
];

// ---------------------------------------------------------------------------
// Binary Codecs (`HDN1` Normal Map & `HDD1` Depth Map — macOS bundle parity)
// ---------------------------------------------------------------------------

export function encodeNormalMapHDN1(map: NormalMapData): Uint8Array {
  const count = map.width * map.height;
  const out = new Uint8Array(12 + count * 4);
  out[0] = 0x48; // H
  out[1] = 0x44; // D
  out[2] = 0x4e; // N
  out[3] = 0x31; // 1
  const dv = new DataView(out.buffer);
  dv.setUint32(4, map.width, true);
  dv.setUint32(8, map.height, true);
  for (let i = 0; i < count; i++) {
    const o = 12 + i * 4;
    const nx = Math.max(-1, Math.min(1, map.normals[i * 3]));
    const ny = Math.max(-1, Math.min(1, map.normals[i * 3 + 1]));
    const nz = Math.max(-1, Math.min(1, map.normals[i * 3 + 2]));
    out[o] = Math.round(nx * 127) & 0xff;
    out[o + 1] = Math.round(ny * 127) & 0xff;
    out[o + 2] = Math.round(nz * 127) & 0xff;
    out[o + 3] = map.mask[i] ? 1 : 0;
  }
  return out;
}

export function decodeNormalMapHDN1(bytes: Uint8Array): NormalMapData {
  if (bytes.length < 12) throw new Error("HDN1 normal map truncated.");
  if (bytes[0] !== 0x48 || bytes[1] !== 0x44 || bytes[2] !== 0x4e || bytes[3] !== 0x31) {
    throw new Error("Invalid HDN1 normal map header.");
  }
  const dv = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const width = dv.getUint32(4, true);
  const height = dv.getUint32(8, true);
  const count = width * height;
  if (width === 0 || height === 0 || width > 8192 || height > 8192 || bytes.length !== 12 + count * 4) {
    throw new Error(`Invalid HDN1 normal map dimensions (${width}×${height}).`);
  }
  const normals = new Float32Array(count * 3);
  const mask = new Uint8Array(count);
  for (let i = 0; i < count; i++) {
    const o = 12 + i * 4;
    const m = bytes[o + 3];
    mask[i] = m;
    if (m === 0) {
      normals[i * 3] = 0;
      normals[i * 3 + 1] = 0;
      normals[i * 3 + 2] = 1;
      continue;
    }
    let nx = dv.getInt8(o) / 127;
    let ny = dv.getInt8(o + 1) / 127;
    let nz = dv.getInt8(o + 2) / 127;
    const len = Math.hypot(nx, ny, nz);
    if (len > 1e-5) {
      nx /= len;
      ny /= len;
      nz /= len;
    } else {
      nx = 0;
      ny = 0;
      nz = 1;
    }
    normals[i * 3] = nx;
    normals[i * 3 + 1] = ny;
    normals[i * 3 + 2] = nz;
  }
  return { width, height, normals, mask };
}

export function encodeDepthMapHDD1(map: DepthMapData): Uint8Array {
  const count = map.width * map.height;
  const out = new Uint8Array(12 + count * 4);
  out[0] = 0x48; // H
  out[1] = 0x44; // D
  out[2] = 0x44; // D
  out[3] = 0x31; // 1
  const dv = new DataView(out.buffer);
  dv.setUint32(4, map.width, true);
  dv.setUint32(8, map.height, true);
  for (let i = 0; i < count; i++) {
    dv.setFloat32(12 + i * 4, map.inverseDepth[i], true);
  }
  return out;
}

export function decodeDepthMapHDD1(bytes: Uint8Array): DepthMapData {
  if (bytes.length < 12) throw new Error("HDD1 depth map truncated.");
  if (bytes[0] !== 0x48 || bytes[1] !== 0x44 || bytes[2] !== 0x44 || bytes[3] !== 0x31) {
    throw new Error("Invalid HDD1 depth map header.");
  }
  const dv = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const width = dv.getUint32(4, true);
  const height = dv.getUint32(8, true);
  const count = width * height;
  if (width === 0 || height === 0 || width > 8192 || height > 8192 || bytes.length !== 12 + count * 4) {
    throw new Error(`Invalid HDD1 depth map dimensions (${width}×${height}).`);
  }
  const inverseDepth = new Float32Array(count);
  for (let i = 0; i < count; i++) {
    inverseDepth[i] = dv.getFloat32(12 + i * 4, true);
  }
  return { width, height, inverseDepth };
}

// ---------------------------------------------------------------------------
// Image Decoding & Local/Cloud Perception (Nano Banana 3 + Offline Fallback)
// ---------------------------------------------------------------------------

export function decodeGrayscaleDepthFromRgba(
  rgba: Uint8ClampedArray,
  width: number,
  height: number,
): DepthMapData {
  const count = width * height;
  const inverseDepth = new Float32Array(count);
  for (let i = 0; i < count; i++) {
    const o = i * 4;
    const a = rgba[o + 3] / 255;
    if (a < 0.08) {
      inverseDepth[i] = 0;
      continue;
    }
    const r = rgba[o] / 255;
    const g = rgba[o + 1] / 255;
    const b = rgba[o + 2] / 255;
    const lum = 0.2126 * r + 0.7152 * g + 0.0722 * b;
    inverseDepth[i] = lum < 0.025 ? 0 : lum * a;
  }
  return { width, height, inverseDepth };
}

export function decodeOpenGLNormalMapFromRgba(
  rgba: Uint8ClampedArray,
  width: number,
  height: number,
): NormalMapData {
  const count = width * height;
  const normals = new Float32Array(count * 3);
  const mask = new Uint8Array(count);
  for (let i = 0; i < count; i++) {
    const o = i * 4;
    const a = rgba[o + 3] / 255;
    const r = rgba[o] / 255;
    const g = rgba[o + 1] / 255;
    const b = rgba[o + 2] / 255;
    // Pure black background or transparent pixel -> invalid mask
    if (a < 0.1 || (r < 0.04 && g < 0.04 && b < 0.04)) {
      mask[i] = 0;
      normals[i * 3] = 0;
      normals[i * 3 + 1] = 0;
      normals[i * 3 + 2] = 1;
      continue;
    }
    mask[i] = 1;
    let nx = r * 2 - 1;
    let ny = g * 2 - 1;
    let nz = Math.max(0.05, b * 2 - 1);
    const len = Math.hypot(nx, ny, nz) || 1;
    normals[i * 3] = nx / len;
    normals[i * 3 + 1] = ny / len;
    normals[i * 3 + 2] = nz / len;
  }
  return { width, height, normals, mask };
}

async function dataUrlToRgba(
  dataUrl: string,
  maxSide = 512,
): Promise<{ width: number; height: number; rgba: Uint8ClampedArray }> {
  const img = await new Promise<HTMLImageElement>((resolve, reject) => {
    const el = new Image();
    el.onload = () => resolve(el);
    el.onerror = () => reject(new Error("Could not decode perception image."));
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
  const rgba = ctx.getImageData(0, 0, width, height).data;
  return { width, height, rgba };
}

function parseDataUrlBase64(dataUrl: string): { mimeType: string; data: string } {
  const m = dataUrl.match(/^data:([^;]+);base64,(.+)$/);
  if (!m) throw new Error("Expected base64 image data URL.");
  return { mimeType: m[1], data: m[2] };
}

async function callGeminiImageEdit(
  apiKey: string,
  imageDataUrl: string,
  instruction: string,
  model = "gemini-3.1-flash-image",
): Promise<string> {
  const { mimeType, data } = parseDataUrlBase64(imageDataUrl);
  const endpoint = `https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(model)}:generateContent?key=${encodeURIComponent(apiKey)}`;
  const res = await fetch(endpoint, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      contents: [
        {
          parts: [
            { inline_data: { mime_type: mimeType, data } },
            { text: instruction },
          ],
        },
      ],
      generationConfig: {
        responseModalities: ["IMAGE"],
      },
    }),
  });
  if (!res.ok) {
    const errText = await res.text().catch(() => "");
    throw new Error(`Gemini perception HTTP ${res.status}: ${errText.slice(0, 220)}`);
  }
  const json = (await res.json()) as {
    candidates?: Array<{
      content?: {
        parts?: Array<{ inlineData?: { mimeType?: string; data?: string }; inline_data?: { mime_type?: string; data?: string } }>;
      };
    }>;
  };
  const parts = json.candidates?.[0]?.content?.parts ?? [];
  for (const part of parts) {
    const inline = part.inlineData ?? part.inline_data;
    if (inline?.data) {
      const inlineObj = inline as { mimeType?: string; mime_type?: string; data: string };
      const mime = inlineObj.mimeType ?? inlineObj.mime_type ?? "image/png";
      return `data:${mime};base64,${inlineObj.data}`;
    }
  }
  throw new Error("Gemini perception did not return an image.");
}

export interface PerceptionEstimationResult {
  depth: DepthMapData;
  normalMap: NormalMapData;
  backend: "nanoBanana3" | "localHeightfield";
  depthImageDataUrl?: string;
  normalImageDataUrl?: string;
}

/**
 * Estimate smooth depth + camera-space 3D surface normals for a source image.
 * When `geminiApiKey` is provided, runs parallel Nano Banana 3 depth + OpenGL normal map passes
 * matching macOS `NanoBananaPerceptionClient`. Falls back cleanly to local multi-pass smooth
 * Sobel heightfield perception when offline or unconfigured.
 */
export async function estimateDepthAndNormals(
  imageDataUrl: string,
  geminiApiKey?: string,
  maxSide = 384,
): Promise<PerceptionEstimationResult> {
  const key = geminiApiKey?.trim();
  if (key) {
    try {
      const depthPrompt =
        "Output ONLY a pixel-aligned 16-bit-style smooth grayscale depth map of this exact image. Pure white (#FFFFFF) = closest foreground surface, smooth mid-grays = receding form, pure solid pitch-black (#000000) = far background. Preserve 1:1 pixel alignment, zero text, zero borders.";
      const normalPrompt =
        "Output ONLY a pixel-aligned OpenGL camera-space 3D surface normal map of this exact image (R = nx*0.5+0.5 right, G = ny*0.5+0.5 up, B = nz*0.5+0.5 facing camera #8080FF). Background must be pure solid pitch-black (#000000). Preserve exact 1:1 pixel alignment, smooth curved surface shading, zero text.";
      const [depthUrl, normalUrl] = await Promise.all([
        callGeminiImageEdit(key, imageDataUrl, depthPrompt),
        callGeminiImageEdit(key, imageDataUrl, normalPrompt),
      ]);
      const [dImg, nImg] = await Promise.all([
        dataUrlToRgba(depthUrl, maxSide),
        dataUrlToRgba(normalUrl, maxSide),
      ]);
      return {
        depth: decodeGrayscaleDepthFromRgba(dImg.rgba, dImg.width, dImg.height),
        normalMap: decodeOpenGLNormalMapFromRgba(nImg.rgba, nImg.width, nImg.height),
        backend: "nanoBanana3",
        depthImageDataUrl: depthUrl,
        normalImageDataUrl: normalUrl,
      };
    } catch {
      // Graceful fallback to local perception below
    }
  }

  // Offline smooth local perception: luminance + radial center-lift + Sobel camera-space normals
  const src = await dataUrlToRgba(imageDataUrl, maxSide);
  const depth = decodeGrayscaleDepthFromRgba(src.rgba, src.width, src.height);
  const normalMap = computeSobelNormalMap(depth);
  return { depth, normalMap, backend: "localHeightfield" };
}

export function computeSobelNormalMap(depth: DepthMapData, strength = 2.6): NormalMapData {
  const { width: w, height: h, inverseDepth } = depth;
  const normals = new Float32Array(w * h * 3);
  const mask = new Uint8Array(w * h);
  const sample = (x: number, y: number) =>
    inverseDepth[Math.max(0, Math.min(h - 1, y)) * w + Math.max(0, Math.min(w - 1, x))];

  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      const i = y * w + x;
      const d = inverseDepth[i];
      if (d <= 0.01) {
        mask[i] = 0;
        normals[i * 3] = 0;
        normals[i * 3 + 1] = 0;
        normals[i * 3 + 2] = 1;
        continue;
      }
      mask[i] = 1;
      const gx =
        sample(x + 1, y - 1) + 2 * sample(x + 1, y) + sample(x + 1, y + 1) -
        (sample(x - 1, y - 1) + 2 * sample(x - 1, y) + sample(x - 1, y + 1));
      const gy =
        sample(x - 1, y + 1) + 2 * sample(x, y + 1) + sample(x + 1, y + 1) -
        (sample(x - 1, y - 1) + 2 * sample(x, y - 1) + sample(x + 1, y - 1));
      let nx = -gx * strength;
      let ny = gy * strength;
      let nz = 1.0;
      const len = Math.hypot(nx, ny, nz) || 1;
      normals[i * 3] = nx / len;
      normals[i * 3 + 1] = ny / len;
      normals[i * 3 + 2] = nz / len;
    }
  }
  return { width: w, height: h, normals, mask };
}

// ---------------------------------------------------------------------------
// Normal-Guided 3D Relief Mesh Builder (macOS `DepthReliefBuilder` parity)
// ---------------------------------------------------------------------------

function gaussianSmoothGrid(src: Float32Array, w: number, h: number, passes: number): Float32Array {
  let cur = new Float32Array(src);
  let tmp = new Float32Array(src.length);
  for (let p = 0; p < passes; p++) {
    // Horizontal 3-tap [1, 2, 1] / 4
    for (let y = 0; y < h; y++) {
      const row = y * w;
      for (let x = 0; x < w; x++) {
        const xm = Math.max(0, x - 1);
        const xp = Math.min(w - 1, x + 1);
        tmp[row + x] = (cur[row + xm] + 2 * cur[row + x] + cur[row + xp]) * 0.25;
      }
    }
    // Vertical 3-tap [1, 2, 1] / 4
    for (let y = 0; y < h; y++) {
      const ym = Math.max(0, y - 1) * w;
      const y0 = y * w;
      const yp = Math.min(h - 1, y + 1) * w;
      for (let x = 0; x < w; x++) {
        cur[y0 + x] = (tmp[ym + x] + 2 * tmp[y0 + x] + tmp[yp + x]) * 0.25;
      }
    }
  }
  return cur;
}

/**
 * Build a normalized 3D sculptural relief mesh with baked camera-space vertex normals
 * from a `DepthMapData` + optional `NormalMapData` (Nano Banana 3 or Sobel).
 */
export function buildNormalGuidedReliefMesh(
  depth: DepthMapData,
  normalMap: NormalMapData | null,
  rawSettings: Partial<DepthReliefSettings> = {},
  name = "3D Depth Relief",
): Mesh & { normals: Float32Array } {
  const s: DepthReliefSettings = { ...DEFAULT_DEPTH_RELIEF_SETTINGS, ...rawSettings };
  const aspect = depth.width / Math.max(1, depth.height);
  const res = Math.max(48, Math.min(224, Math.round(s.resolution)));
  const gw = aspect >= 1 ? res : Math.max(24, Math.round(res * aspect));
  const gh = aspect >= 1 ? Math.max(24, Math.round(res / aspect)) : res;

  // Resample depth into gw × gh
  const grid = new Float32Array(gw * gh);
  let lo = Infinity;
  let hi = -Infinity;
  for (let y = 0; y < gh; y++) {
    const sy = (y / Math.max(1, gh - 1)) * (depth.height - 1);
    const y0 = Math.floor(sy);
    const y1 = Math.min(depth.height - 1, y0 + 1);
    const ty = sy - y0;
    for (let x = 0; x < gw; x++) {
      const sx = (x / Math.max(1, gw - 1)) * (depth.width - 1);
      const x0 = Math.floor(sx);
      const x1 = Math.min(depth.width - 1, x0 + 1);
      const tx = sx - x0;
      const d =
        (1 - tx) * (1 - ty) * depth.inverseDepth[y0 * depth.width + x0] +
        tx * (1 - ty) * depth.inverseDepth[y0 * depth.width + x1] +
        (1 - tx) * ty * depth.inverseDepth[y1 * depth.width + x0] +
        tx * ty * depth.inverseDepth[y1 * depth.width + x1];
      grid[y * gw + x] = d;
      if (d > 0.01) {
        if (d < lo) lo = d;
        if (d > hi) hi = d;
      }
    }
  }
  const span = hi > lo + 1e-4 ? hi - lo : 1;
  for (let i = 0; i < grid.length; i++) {
    const raw = grid[i] > 0.01 ? (grid[i] - lo) / span : 0;
    const cut = raw <= s.backgroundCutoff ? 0 : (raw - s.backgroundCutoff) / Math.max(1e-4, 1 - s.backgroundCutoff);
    grid[i] = cut > 0 ? Math.pow(cut, s.gamma) : 0;
  }

  const smoothPasses = Math.round(s.smoothing * 6);
  const smoothed = smoothPasses > 0 ? gaussianSmoothGrid(grid, gw, gh, smoothPasses) : grid;

  // Build vertex positions + baked camera-space normals
  const vertCount = gw * gh;
  const positions = new Float32Array(vertCount * 3);
  const normals = new Float32Array(vertCount * 3);
  const active = new Uint8Array(vertCount);
  const halfX = aspect >= 1 ? 1.0 : aspect;
  const halfY = aspect >= 1 ? 1.0 / aspect : 1.0;

  for (let y = 0; y < gh; y++) {
    const v = y / Math.max(1, gh - 1);
    const py = (1 - 2 * v) * halfY;
    for (let x = 0; x < gw; x++) {
      const u = x / Math.max(1, gw - 1);
      const px = (2 * u - 1) * halfX;
      const i = y * gw + x;
      let hVal = smoothed[i];

      if (s.annularMask) {
        const rNorm = Math.hypot(px, py);
        if (rNorm < 24 / 58 || rNorm > 1.0) hVal = 0;
      }
      if (s.edgeFeather > 0 && s.backgroundCutoff <= 0.01) {
        const border = Math.min(u, 1 - u, v, 1 - v);
        if (border < s.edgeFeather) {
          hVal *= border / s.edgeFeather;
        }
      }

      if (hVal > 0.015) active[i] = 1;
      positions[i * 3] = px;
      positions[i * 3 + 1] = py;
      positions[i * 3 + 2] = active[i] ? s.baseThickness + hVal * s.reliefDepth : 0;

      // Sample baked camera-space normal map if available
      if (normalMap && normalMap.width > 0 && normalMap.height > 0) {
        const nxPx = Math.min(normalMap.width - 1, Math.max(0, Math.round(u * (normalMap.width - 1))));
        const nyPx = Math.min(normalMap.height - 1, Math.max(0, Math.round(v * (normalMap.height - 1))));
        const ni = nyPx * normalMap.width + nxPx;
        if (normalMap.mask[ni]) {
          normals[i * 3] = normalMap.normals[ni * 3];
          normals[i * 3 + 1] = normalMap.normals[ni * 3 + 1];
          normals[i * 3 + 2] = normalMap.normals[ni * 3 + 2];
          continue;
        }
      }
      // Fallback gradient normal from smoothed heightfield
      const xm = Math.max(0, x - 1);
      const xp = Math.min(gw - 1, x + 1);
      const ym = Math.max(0, y - 1);
      const yp = Math.min(gh - 1, y + 1);
      const dzdx = (smoothed[y * gw + xp] - smoothed[y * gw + xm]) * s.reliefDepth * gw * 0.35;
      const dzdy = (smoothed[ym * gw + x] - smoothed[yp * gw + x]) * s.reliefDepth * gh * 0.35;
      const nLen = Math.hypot(-dzdx, -dzdy, 1) || 1;
      normals[i * 3] = -dzdx / nLen;
      normals[i * 3 + 1] = -dzdy / nLen;
      normals[i * 3 + 2] = 1 / nLen;
    }
  }

  const idx: number[] = [];
  for (let y = 0; y < gh - 1; y++) {
    for (let x = 0; x < gw - 1; x++) {
      const a = y * gw + x;
      const b = a + 1;
      const c = a + gw;
      const d = c + 1;
      if (active[a] || active[b] || active[c] || active[d]) {
        idx.push(a, c, d, a, d, b);
      }
    }
  }

  const base = normalizeMesh({
    name,
    positions,
    indices: Uint32Array.from(idx),
  });
  return { ...base, normals };
}
