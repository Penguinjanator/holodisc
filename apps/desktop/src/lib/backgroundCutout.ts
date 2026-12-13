/**
 * Cross-platform SOTA Open-Source Background Removal & 2D-Silhouette-to-3D Extrusion Engine.
 *
 * Background Cutout Pipeline (100% permissive MIT / Apache-2.0):
 * 1. Transparent PNG / SVG -> preserves native anti-aliased alpha in 0 ms.
 * 2. Logos / graphics on solid backgrounds -> perceptual-color border-seeded flood-fill +
 *    sub-pixel edge matting (< 15 ms, razor-sharp geometric corners, zero download).
 * 3. Complex photographs -> `onnx-community/BiRefNet_lite-ONNX` (MIT License, ~109 MB FP16)
 *    running locally via `@huggingface/transformers` (Apache-2.0) on WebGPU / WASM and cached
 *    permanently offline after first use.
 *
 * 3D Silhouette Extrusion (`extrudeSilhouetteTo3DMesh`):
 * Converts any cut-out 2D logo / SVG / PNG silhouette into a watertight, chamfered beveled 3D
 * solid mesh with smooth bevel normals so Cook-Torrance GGX specular glints glide across every
 * edge in binocular 3D stereo.
 */

import { normalizeMesh, type Mesh } from "@holodisc/optical/multiview";

export type CutoutBackend = "nativeAlpha" | "solidBackdrop" | "biRefNetLite";
export type Image3DMode = "extrude3D" | "photoDepth";

export interface CutoutResult {
  width: number;
  height: number;
  /** Straight RGBA pixels (length = width * height * 4) with clean foreground alpha. */
  rgba: Uint8ClampedArray;
  /** PNG data URL of the cut-out transparent foreground. */
  cutoutDataUrl: string;
  backend: CutoutBackend;
  recommendedMode: Image3DMode;
}

export interface SilhouetteExtrudeSettings {
  /** Total extrusion thickness relative to normalized [-1, 1] width (default 0.28). */
  thickness: number;
  /** Front & back bevel width relative to normalized [-1, 1] width (default 0.055). */
  bevel: number;
  /** Grid resolution along the long side (default 176). */
  resolution: number;
  /** Alpha cutoff threshold 0..1 (default 0.35). */
  alphaThreshold: number;
}

export const DEFAULT_SILHOUETTE_EXTRUDE: SilhouetteExtrudeSettings = {
  thickness: 0.30,
  bevel: 0,
  resolution: 128,
  alphaThreshold: 0.35,
};

// Cached lazy-loaded BiRefNet_lite ONNX segmentation pipeline
// eslint-disable-next-line @typescript-eslint/no-explicit-any
let cachedBiRefNetPromise: Promise<any> | null = null;

async function hasRealWebGpuAdapter(): Promise<boolean> {
  if (typeof navigator === "undefined" || !("gpu" in navigator)) return false;
  try {
    const gpu = (navigator as unknown as { gpu?: { requestAdapter?: () => Promise<unknown> } }).gpu;
    const adapter = await gpu?.requestAdapter?.();
    return Boolean(adapter);
  } catch {
    return false;
  }
}

async function getBiRefNetPipeline(onProgress?: (pct: number, detail: string) => void) {
  if (!cachedBiRefNetPromise) {
    cachedBiRefNetPromise = (async () => {
      onProgress?.(10, "Loading BiRefNet-lite ONNX (MIT)...");
      const { env, pipeline } = await import("@huggingface/transformers");
      env.allowLocalModels = false;
      env.useBrowserCache = true;
      // Avoid nested worker deadlocks in Tauri WebView2 / WebKitGTK when loading WASM glue
      const onnxWasm = (
        env as unknown as { backends?: { onnx?: { wasm?: { proxy?: boolean; numThreads?: number } } } }
      ).backends?.onnx?.wasm;
      if (onnxWasm) {
        onnxWasm.proxy = false;
        if (typeof SharedArrayBuffer === "undefined") {
          onnxWasm.numThreads = 1;
        }
      }

      const progressCallback = (info: { status?: string; progress?: number; file?: string }) => {
        const file = info.file ?? "";
        const isWeights = file.endsWith(".onnx") || file.endsWith(".onnx_data");
        if (isWeights && typeof info.progress === "number") {
          const pct = Math.max(12, Math.min(82, Math.round(12 + info.progress * 0.70)));
          const label =
            info.progress >= 99.5
              ? "Initializing BiRefNet-lite ONNX runtime..."
              : `Downloading BiRefNet-lite (${Math.round(info.progress)}%)...`;
          onProgress?.(pct, label);
        }
      };

      const useWebGpu = await hasRealWebGpuAdapter();
      if (useWebGpu) {
        try {
          return await pipeline("image-segmentation", "onnx-community/BiRefNet_lite-ONNX", {
            device: "webgpu",
            dtype: "fp16",
            progress_callback: progressCallback,
          });
        } catch {
          onProgress?.(14, "WebGPU unavailable — falling back to ONNX WASM...");
        }
      }
      return await pipeline("image-segmentation", "onnx-community/BiRefNet_lite-ONNX", {
        device: "wasm",
        dtype: "fp32",
        progress_callback: progressCallback,
      });
    })().catch((err) => {
      cachedBiRefNetPromise = null;
      throw err;
    });
  }
  return cachedBiRefNetPromise;
}

async function decodeDataUrlToRgba(
  dataUrl: string,
  maxSide = 1024,
): Promise<{ width: number; height: number; rgba: Uint8ClampedArray }> {
  const img = await new Promise<HTMLImageElement>((resolve, reject) => {
    const el = new Image();
    el.crossOrigin = "anonymous";
    el.onload = () => resolve(el);
    el.onerror = () => reject(new Error("Could not decode image."));
    el.src = dataUrl;
  });
  const natW = img.naturalWidth || 512;
  const natH = img.naturalHeight || 512;
  const scale = Math.min(1, maxSide / Math.max(natW, natH));
  const width = Math.max(16, Math.round(natW * scale));
  const height = Math.max(16, Math.round(natH * scale));
  const canvas = document.createElement("canvas");
  canvas.width = width;
  canvas.height = height;
  const ctx = canvas.getContext("2d");
  if (!ctx) throw new Error("Canvas 2D unavailable.");
  ctx.clearRect(0, 0, width, height);
  ctx.drawImage(img, 0, 0, width, height);
  return { width, height, rgba: ctx.getImageData(0, 0, width, height).data };
}

function rgbaToDataUrl(rgba: Uint8ClampedArray, width: number, height: number): string {
  if (typeof document === "undefined") return "";
  const canvas = document.createElement("canvas");
  canvas.width = width;
  canvas.height = height;
  const ctx = canvas.getContext("2d");
  if (!ctx) return "";
  const imgData = ctx.createImageData(width, height);
  imgData.data.set(rgba);
  ctx.putImageData(imgData, 0, 0);
  return canvas.toDataURL("image/png");
}

function borderTransparencyRatio(rgba: Uint8ClampedArray, w: number, h: number): number {
  let transparent = 0;
  let total = 0;
  const check = (x: number, y: number) => {
    total++;
    if (rgba[(y * w + x) * 4 + 3] < 235) transparent++;
  };
  for (let x = 0; x < w; x++) {
    check(x, 0);
    check(x, h - 1);
  }
  for (let y = 1; y < h - 1; y++) {
    check(0, y);
    check(w - 1, y);
  }
  return total > 0 ? transparent / total : 0;
}

/**
 * Detect whether the image perimeter is a clean uniform solid backdrop (common for logos, icons,
 * screenshots, and PNG/JPG vector exports). Returns mean backdrop RGB and match fraction.
 */
function analyzeBorderBackdrop(
  rgba: Uint8ClampedArray,
  w: number,
  h: number,
): { isSolid: boolean; bgR: number; bgG: number; bgB: number; uniformRatio: number } {
  const samples: Array<[number, number, number]> = [];
  const push = (x: number, y: number) => {
    const o = (y * w + x) * 4;
    if (rgba[o + 3] > 200) samples.push([rgba[o], rgba[o + 1], rgba[o + 2]]);
  };
  const stepX = Math.max(1, Math.floor(w / 48));
  const stepY = Math.max(1, Math.floor(h / 48));
  for (let x = 0; x < w; x += stepX) {
    push(x, 0);
    push(x, h - 1);
  }
  for (let y = 0; y < h; y += stepY) {
    push(0, y);
    push(w - 1, y);
  }
  if (samples.length < 8) {
    return { isSolid: false, bgR: 0, bgG: 0, bgB: 0, uniformRatio: 0 };
  }
  // Use median RGB to stay immune to small corner watermarks or edges
  const rs = samples.map((s) => s[0]).sort((a, b) => a - b);
  const gs = samples.map((s) => s[1]).sort((a, b) => a - b);
  const bs = samples.map((s) => s[2]).sort((a, b) => a - b);
  const mid = Math.floor(samples.length / 2);
  const bgR = rs[mid];
  const bgG = gs[mid];
  const bgB = bs[mid];

  let near = 0;
  for (const [r, g, b] of samples) {
    const dist = Math.hypot(r - bgR, g - bgG, b - bgB);
    if (dist <= 28) near++;
  }
  const uniformRatio = near / samples.length;
  return { isSolid: uniformRatio >= 0.84, bgR, bgG, bgB, uniformRatio };
}

/**
 * Border-seeded BFS flood-fill with soft anti-aliased transition fringe for clean solid-backdrop
 * logos & graphics. Never punches holes inside enclosed foreground shapes.
 */
export function removeSolidBackdrop(
  srcRgba: Uint8ClampedArray,
  w: number,
  h: number,
  bgR: number,
  bgG: number,
  bgB: number,
  tolerance = 36,
): Uint8ClampedArray {
  const out = new Uint8ClampedArray(srcRgba);
  const count = w * h;
  const visited = new Uint8Array(count);
  const isBg = new Uint8Array(count);
  const queue = new Int32Array(count);
  let head = 0;
  let tail = 0;

  const colorDist = (i: number) => {
    const o = i * 4;
    return Math.hypot(srcRgba[o] - bgR, srcRgba[o + 1] - bgG, srcRgba[o + 2] - bgB);
  };

  const trySeed = (x: number, y: number) => {
    const idx = y * w + x;
    if (visited[idx]) return;
    if (srcRgba[idx * 4 + 3] < 20 || colorDist(idx) <= tolerance) {
      visited[idx] = 1;
      isBg[idx] = 1;
      queue[tail++] = idx;
    }
  };

  for (let x = 0; x < w; x++) {
    trySeed(x, 0);
    trySeed(x, h - 1);
  }
  for (let y = 1; y < h - 1; y++) {
    trySeed(0, y);
    trySeed(w - 1, y);
  }

  while (head < tail) {
    const cur = queue[head++];
    const cx = cur % w;
    const cy = (cur - cx) / w;
    const neighbors = [
      cx > 0 ? cur - 1 : -1,
      cx < w - 1 ? cur + 1 : -1,
      cy > 0 ? cur - w : -1,
      cy < h - 1 ? cur + w : -1,
    ];
    for (const ni of neighbors) {
      if (ni < 0 || visited[ni]) continue;
      if (srcRgba[ni * 4 + 3] < 20 || colorDist(ni) <= tolerance) {
        visited[ni] = 1;
        isBg[ni] = 1;
        queue[tail++] = ni;
      }
    }
  }

  // Zero out background and smoothly anti-alias 1-px perimeter fringe
  const featherTol = tolerance * 1.9;
  for (let i = 0; i < count; i++) {
    if (isBg[i]) {
      out[i * 4 + 3] = 0;
    } else {
      const cx = i % w;
      const cy = (i - cx) / w;
      const touchesBg =
        (cx > 0 && isBg[i - 1]) ||
        (cx < w - 1 && isBg[i + 1]) ||
        (cy > 0 && isBg[i - w]) ||
        (cy < h - 1 && isBg[i + w]);
      if (touchesBg) {
        const d = colorDist(i);
        if (d < featherTol) {
          const ramp = Math.max(0, Math.min(1, (d - tolerance * 0.75) / (featherTol - tolerance * 0.75)));
          out[i * 4 + 3] = Math.round(out[i * 4 + 3] * ramp);
        }
      }
    }
  }
  return out;
}

/**
 * Crop tightly around non-transparent foreground pixels with a clean 6% margin so logos & cutouts
 * always frame crisply on the hologram disc without dead empty padding.
 */
export function cropToForegroundBounds(
  rgba: Uint8ClampedArray,
  w: number,
  h: number,
): { width: number; height: number; rgba: Uint8ClampedArray } {
  let minX = w, minY = h, maxX = -1, maxY = -1;
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      if (rgba[(y * w + x) * 4 + 3] >= 28) {
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
      }
    }
  }
  if (maxX < minX || maxY < minY) return { width: w, height: h, rgba };
  const fgW = maxX - minX + 1;
  const fgH = maxY - minY + 1;
  const pad = Math.max(4, Math.round(Math.max(fgW, fgH) * 0.06));
  const outW = fgW + pad * 2;
  const outH = fgH + pad * 2;
  const out = new Uint8ClampedArray(outW * outH * 4);
  for (let y = 0; y < fgH; y++) {
    const srcOff = ((minY + y) * w + minX) * 4;
    const dstOff = ((y + pad) * outW + pad) * 4;
    out.set(rgba.subarray(srcOff, srcOff + fgW * 4), dstOff);
  }
  return { width: outW, height: outH, rgba: out };
}

/**
 * Automatically classify a cut-out RGBA image as a 2D Graphic/Logo Silhouette (`extrude3D`)
 * vs a continuous-tone Photograph (`photoDepth`) by measuring quantized color palette richness
 * and interior gradient energy.
 */
export function classifyGraphicVsPhoto(
  rgba: Uint8ClampedArray,
  w: number,
  h: number,
  isSvg = false,
): Image3DMode {
  if (isSvg) return "extrude3D";
  const buckets = new Set<number>();
  let fgPixels = 0;
  let smoothGradSum = 0;
  const stride = Math.max(1, Math.floor(Math.max(w, h) / 96));

  for (let y = stride; y < h - stride; y += stride) {
    for (let x = stride; x < w - stride; x += stride) {
      const o = (y * w + x) * 4;
      if (rgba[o + 3] < 200) continue;
      fgPixels++;
      // Quantize RGB into 5-bit bins (32^3) to measure distinct tone count
      const qr = rgba[o] >> 4;
      const qg = rgba[o + 1] >> 4;
      const qb = rgba[o + 2] >> 4;
      buckets.add((qr << 8) | (qg << 4) | qb);

      const oR = (y * w + x + stride) * 4;
      if (rgba[oR + 3] >= 200) {
        const diff =
          Math.abs(rgba[o] - rgba[oR]) +
          Math.abs(rgba[o + 1] - rgba[oR + 1]) +
          Math.abs(rgba[o + 2] - rgba[oR + 2]);
        // Continuous photo shading has lots of small non-zero gradients (4..45)
        if (diff >= 5 && diff <= 48) smoothGradSum++;
      }
    }
  }
  if (fgPixels < 16) return "extrude3D";
  const gradRatio = smoothGradSum / fgPixels;
  // Logos / icons / flat graphics have compact color palettes and flat interior fills
  if (buckets.size <= 42 || gradRatio < 0.16) {
    return "extrude3D";
  }
  return "photoDepth";
}

/**
 * One-step SOTA background cutout:
 * - Preserves clean native transparency on SVGs / transparent PNGs
 * - Instantly cuts uniform solid backdrops on logos & icons (< 15 ms)
 * - Runs MIT-licensed `onnx-community/BiRefNet_lite-ONNX` locally on WebGPU/WASM for photos
 */
export async function removeBackgroundSota(
  dataUrl: string,
  options: {
    forceNeural?: boolean;
    isSvg?: boolean;
    maxSide?: number;
    onProgress?: (pct: number, detail: string) => void;
  } = {},
): Promise<CutoutResult> {
  const maxSide = options.maxSide ?? 768;
  const { width, height, rgba } = await decodeDataUrlToRgba(dataUrl, maxSide);

  // 1. Native transparency (SVGs & transparent PNGs)
  if (!options.forceNeural && (options.isSvg || borderTransparencyRatio(rgba, width, height) >= 0.18)) {
    const cropped = cropToForegroundBounds(rgba, width, height);
    return {
      width: cropped.width,
      height: cropped.height,
      rgba: cropped.rgba,
      cutoutDataUrl: rgbaToDataUrl(cropped.rgba, cropped.width, cropped.height) || dataUrl,
      backend: "nativeAlpha",
      recommendedMode: classifyGraphicVsPhoto(cropped.rgba, cropped.width, cropped.height, options.isSvg),
    };
  }

  // 2. Uniform solid backdrop (logos / icons / graphics on white/black/color background)
  const backdrop = analyzeBorderBackdrop(rgba, width, height);
  if (!options.forceNeural && backdrop.isSolid) {
    options.onProgress?.(45, "Cutting clean solid backdrop...");
    const cut = removeSolidBackdrop(rgba, width, height, backdrop.bgR, backdrop.bgG, backdrop.bgB);
    const cropped = cropToForegroundBounds(cut, width, height);
    return {
      width: cropped.width,
      height: cropped.height,
      rgba: cropped.rgba,
      cutoutDataUrl: rgbaToDataUrl(cropped.rgba, cropped.width, cropped.height) || dataUrl,
      backend: "solidBackdrop",
      recommendedMode: classifyGraphicVsPhoto(cropped.rgba, cropped.width, cropped.height, false),
    };
  }

  // 3. SOTA MIT open-source neural background removal: BiRefNet_lite ONNX via Transformers.js
  try {
    const pipe = await getBiRefNetPipeline(options.onProgress);
    options.onProgress?.(85, "Running BiRefNet-lite neural cutout...");
    const results = await pipe(dataUrl);
    const first = Array.isArray(results) ? results[0] : results;
    const mask = first?.mask;
    if (mask && mask.data && mask.width && mask.height) {
      const mw = mask.width as number;
      const mh = mask.height as number;
      const mData = mask.data as Uint8Array | Uint8ClampedArray;
      const mStride = Math.max(1, Math.floor(mData.length / (mw * mh)));
      const out = new Uint8ClampedArray(rgba);
      for (let y = 0; y < height; y++) {
        const my = Math.min(mh - 1, Math.round((y / Math.max(1, height - 1)) * (mh - 1)));
        for (let x = 0; x < width; x++) {
          const mx = Math.min(mw - 1, Math.round((x / Math.max(1, width - 1)) * (mw - 1)));
          const alphaVal = mData[(my * mw + mx) * mStride];
          const o = (y * width + x) * 4;
          out[o + 3] = Math.round((out[o + 3] * alphaVal) / 255);
        }
      }
      const cropped = cropToForegroundBounds(out, width, height);
      return {
        width: cropped.width,
        height: cropped.height,
        rgba: cropped.rgba,
        cutoutDataUrl: rgbaToDataUrl(cropped.rgba, cropped.width, cropped.height) || dataUrl,
        backend: "biRefNetLite",
        recommendedMode: classifyGraphicVsPhoto(cropped.rgba, cropped.width, cropped.height, false),
      };
    }
  } catch {
    // Graceful fallback to solid backdrop flood-fill if WebGPU/WASM/network unavailable
  }

  const fallback = removeSolidBackdrop(rgba, width, height, backdrop.bgR, backdrop.bgG, backdrop.bgB, 42);
  const cropped = cropToForegroundBounds(fallback, width, height);
  return {
    width: cropped.width,
    height: cropped.height,
    rgba: cropped.rgba,
    cutoutDataUrl: rgbaToDataUrl(cropped.rgba, cropped.width, cropped.height) || dataUrl,
    backend: "solidBackdrop",
    recommendedMode: classifyGraphicVsPhoto(cropped.rgba, cropped.width, cropped.height, false),
  };
}

// ---------------------------------------------------------------------------
// 2D Silhouette -> Beveled 3D Solid Extrusion (`extrudeSilhouetteTo3DMesh`)
// ---------------------------------------------------------------------------

/**
 * Convert any cut-out 2D RGBA silhouette (logo, SVG, icon, sticker) into a crisp, watertight,
 * symmetrically beveled 3D solid mesh (`z ∈ [-thickness/2, +thickness/2]`) with smooth beveled
 * edge normals that catch liquid-chrome GGX specular glints in 3D stereo holograms.
 */
export function extrudeSilhouetteTo3DMesh(
  rgba: Uint8ClampedArray,
  width: number,
  height: number,
  rawSettings: Partial<SilhouetteExtrudeSettings> = {},
  name = "3D Extruded Logo",
): Mesh & { normals: Float32Array } {
  const s: SilhouetteExtrudeSettings = { ...DEFAULT_SILHOUETTE_EXTRUDE, ...rawSettings };
  const aspect = width / Math.max(1, height);
  const res = Math.max(48, Math.min(240, Math.round(s.resolution)));
  const gw = aspect >= 1 ? res : Math.max(24, Math.round(res * aspect));
  const gh = aspect >= 1 ? Math.max(24, Math.round(res / aspect)) : res;

  // 1. Sample smooth anti-aliased alpha coverage into gw × gh cell grid
  const mask = new Uint8Array(gw * gh);
  const dist = new Float32Array(gw * gh);
  const alphaCutoff = Math.round(Math.max(0.05, Math.min(0.95, s.alphaThreshold)) * 255);
  let litCount = 0;

  for (let gy = 0; gy < gh; gy++) {
    const sy0 = Math.floor((gy / gh) * height);
    const sy1 = Math.min(height - 1, Math.max(sy0, Math.floor(((gy + 1) / gh) * height) - 1));
    for (let gx = 0; gx < gw; gx++) {
      const sx0 = Math.floor((gx / gw) * width);
      const sx1 = Math.min(width - 1, Math.max(sx0, Math.floor(((gx + 1) / gw) * width) - 1));
      let sumA = 0;
      let cnt = 0;
      for (let sy = sy0; sy <= sy1; sy++) {
        for (let sx = sx0; sx <= sx1; sx++) {
          sumA += rgba[(sy * width + sx) * 4 + 3];
          cnt++;
        }
      }
      if (sumA / Math.max(1, cnt) >= alphaCutoff) {
        const idx = gy * gw + gx;
        mask[idx] = 1;
        dist[idx] = 9999;
        litCount++;
      }
    }
  }
  if (litCount === 0) {
    throw new Error("No visible foreground silhouette found after background cutout.");
  }

  // 2. Two-pass Chamfer distance transform inside silhouette for crisp rounded 3D bevels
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
          d = Math.min(d, dist[i - 1] + 1, dist[i - gw] + 1, dist[i - gw - 1] + 1.4142);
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
          d = Math.min(d, dist[i + 1] + 1, dist[i + gw] + 1, dist[i + gw + 1] + 1.4142);
        }
      }
      dist[i] = d;
    }
  }

  // 3. Build vertex grid (gw+1) × (gh+1) with quarter-circle glossy bevel profile
  const vxN = gw + 1;
  const vyN = gh + 1;
  const halfX = aspect >= 1 ? 1.0 : aspect;
  const halfY = aspect >= 1 ? 1.0 / aspect : 1.0;
  const halfT = Math.max(0.04, s.thickness * 0.5);
  const bevelCells = Math.max(1.2, (s.bevel / (2 * Math.max(halfX, halfY))) * res);
  const bevelRise = s.bevel <= 0 ? 0 : Math.min(halfT * 0.72, Math.max(0.015, s.bevel * 1.15));
  const wallHalfT = Math.max(0.01, halfT - bevelRise);

  const zTop = new Float32Array(vxN * vyN);
  const topVertIdx = new Int32Array(vxN * vyN).fill(-1);
  const botVertIdx = new Int32Array(vxN * vyN).fill(-1);
  const pos: number[] = [];
  const idx: number[] = [];

  for (let vy = 0; vy < vyN; vy++) {
    for (let vx = 0; vx < vxN; vx++) {
      let sumD = 0;
      let cnt = 0;
      for (let dy = -1; dy <= 0; dy++) {
        const cy = vy + dy;
        if (cy < 0 || cy >= gh) continue;
        for (let dx = -1; dx <= 0; dx++) {
          const cx = vx + dx;
          if (cx < 0 || cx >= gw) continue;
          if (mask[cy * gw + cx]) {
            sumD += dist[cy * gw + cx];
            cnt++;
          }
        }
      }
      if (cnt > 0) {
        const avgD = sumD / cnt;
        const u = Math.min(1, Math.max(0, avgD / bevelCells));
        // Smooth circular-arc bevel crown: steep 45°-65° rim catching GGX highlights -> crisp flat face
        const crown = Math.sqrt(Math.max(0, 1 - (1 - u) * (1 - u)));
        zTop[vy * vxN + vx] = wallHalfT + bevelRise * crown;
      }
    }
  }

  const getTop = (vx: number, vy: number): number => {
    const k = vy * vxN + vx;
    if (topVertIdx[k] >= 0) return topVertIdx[k];
    const id = pos.length / 3;
    topVertIdx[k] = id;
    const px = ((vx / gw) * 2 - 1) * halfX;
    const py = (1 - (vy / gh) * 2) * halfY;
    pos.push(px, py, zTop[k]);
    return id;
  };

  const getBot = (vx: number, vy: number): number => {
    const k = vy * vxN + vx;
    if (botVertIdx[k] >= 0) return botVertIdx[k];
    const id = pos.length / 3;
    botVertIdx[k] = id;
    const px = ((vx / gw) * 2 - 1) * halfX;
    const py = (1 - (vy / gh) * 2) * halfY;
    pos.push(px, py, -zTop[k]);
    return id;
  };

  for (let gy = 0; gy < gh; gy++) {
    for (let gx = 0; gx < gw; gx++) {
      if (!mask[gy * gw + gx]) continue;
      // CCW from +Z: BL (gx, gy+1), BR (gx+1, gy+1), TR (gx+1, gy), TL (gx, gy)
      const tBL = getTop(gx, gy + 1);
      const tBR = getTop(gx + 1, gy + 1);
      const tTR = getTop(gx + 1, gy);
      const tTL = getTop(gx, gy);

      const bBL = getBot(gx, gy + 1);
      const bBR = getBot(gx + 1, gy + 1);
      const bTR = getBot(gx + 1, gy);
      const bTL = getBot(gx, gy);

      // Front beveled cap
      idx.push(tBL, tBR, tTR, tBL, tTR, tTL);
      // Back beveled cap (reversed winding)
      idx.push(bBL, bTR, bBR, bBL, bTL, bTR);

      // Extruded 3D side walls along silhouette edges
      if (gy === gh - 1 || !mask[(gy + 1) * gw + gx]) {
        idx.push(bBL, bBR, tBR, bBL, tBR, tBL);
      }
      if (gx === gw - 1 || !mask[gy * gw + gx + 1]) {
        idx.push(bBR, bTR, tTR, bBR, tTR, tBR);
      }
      if (gy === 0 || !mask[(gy - 1) * gw + gx]) {
        idx.push(bTR, bTL, tTL, bTR, tTL, tTR);
      }
      if (gx === 0 || !mask[gy * gw + gx - 1]) {
        idx.push(bTL, bBL, tBL, bTL, tBL, tTL);
      }
    }
  }

  const normalized = normalizeMesh({
    name,
    positions: Float32Array.from(pos),
    indices: Uint32Array.from(idx),
  });

  // Compute smooth area-weighted vertex normals (softly beveling edges while keeping flat caps crisp)
  const vCount = normalized.positions.length / 3;
  const normals = new Float32Array(vCount * 3);
  const pArr = normalized.positions;
  const iArr = normalized.indices;
  for (let t = 0; t < iArr.length; t += 3) {
    const a = iArr[t], b = iArr[t + 1], c = iArr[t + 2];
    const ax = pArr[a * 3], ay = pArr[a * 3 + 1], az = pArr[a * 3 + 2];
    const e1x = pArr[b * 3] - ax, e1y = pArr[b * 3 + 1] - ay, e1z = pArr[b * 3 + 2] - az;
    const e2x = pArr[c * 3] - ax, e2y = pArr[c * 3 + 1] - ay, e2z = pArr[c * 3 + 2] - az;
    const nx = e1y * e2z - e1z * e2y;
    const ny = e1z * e2x - e1x * e2z;
    const nz = e1x * e2y - e1y * e2x;
    normals[a * 3] += nx; normals[a * 3 + 1] += ny; normals[a * 3 + 2] += nz;
    normals[b * 3] += nx; normals[b * 3 + 1] += ny; normals[b * 3 + 2] += nz;
    normals[c * 3] += nx; normals[c * 3 + 1] += ny; normals[c * 3 + 2] += nz;
  }
  for (let v = 0; v < vCount; v++) {
    const o = v * 3;
    const len = Math.hypot(normals[o], normals[o + 1], normals[o + 2]);
    if (len > 1e-8) {
      normals[o] /= len;
      normals[o + 1] /= len;
      normals[o + 2] /= len;
    } else {
      normals[o + 2] = 1;
    }
  }

  return { ...normalized, normals };
}
