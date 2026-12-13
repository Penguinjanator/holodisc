import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { normalizeMesh, type Mesh } from "@holodisc/optical/multiview";
import { meshToObjText } from "../lib/studioEngine";
import type { StudioQueueJob } from "./ActivityQueueDrawer";
import {
  IconClose,
  IconImage,
  IconMagicWand,
  IconPlusCircle,
  IconReset,
  IconSparkles,
} from "./Icons";
import { loadDepthModelPrefs, loadStoredApiKeys, redactSecret } from "./SettingsModal";

export type DepthPlacementMode = "fullDisc" | "ring";

export interface DepthHologramModalProps {
  open: boolean;
  onClose: () => void;
  onOpenSettings?: () => void;
  onEnqueueJob?: (job: Omit<StudioQueueJob, "createdAt"> & { createdAt?: number }) => string | void;
  onUpdateJob?: (id: string, patch: Partial<StudioQueueJob>) => void;
  onAddReliefMesh: (
    name: string,
    mesh: Mesh,
    previewDataUrl: string,
    options?: { placement: DepthPlacementMode; reliefDepthMm: number; objText: string },
  ) => void;
}

interface DecodedSourcePhoto {
  name: string;
  dataUrl: string;
  width: number;
  height: number;
  rgba: Uint8ClampedArray;
}

interface DepthFieldResult {
  size: number;
  depth: Float32Array;
  alpha: Float32Array;
}

function clamp01(v: number): number {
  return v < 0 ? 0 : v > 1 ? 1 : v;
}

async function decodeImageFileToSource(file: File | Blob, fallbackName: string): Promise<DecodedSourcePhoto> {
  const dataUrl = await new Promise<string>((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve(String(reader.result ?? ""));
    reader.onerror = () => reject(new Error("Could not read image file."));
    reader.readAsDataURL(file);
  });

  const img = await new Promise<HTMLImageElement>((resolve, reject) => {
    const el = new Image();
    el.onload = () => resolve(el);
    el.onerror = () => reject(new Error("Could not decode image format."));
    el.src = dataUrl;
  });

  const maxSide = 256;
  const srcW = Math.max(1, img.naturalWidth || img.width || maxSide);
  const srcH = Math.max(1, img.naturalHeight || img.height || maxSide);
  const scale = Math.min(1, maxSide / Math.max(srcW, srcH));
  const width = Math.max(24, Math.round(srcW * scale));
  const height = Math.max(24, Math.round(srcH * scale));

  const canvas = document.createElement("canvas");
  canvas.width = width;
  canvas.height = height;
  const ctx = canvas.getContext("2d");
  if (!ctx) throw new Error("Canvas 2D unavailable.");
  ctx.clearRect(0, 0, width, height);
  ctx.drawImage(img, 0, 0, width, height);
  const rgba = ctx.getImageData(0, 0, width, height).data;

  const rawName = file instanceof File && file.name ? file.name : fallbackName;
  const cleanName = rawName.replace(/\.[^.]+$/, "") || "Photo Relief";
  return { name: cleanName, dataUrl, width, height, rgba };
}

/**
 * Compute an edge-aware bilateral depth map from a decoded photo.
 * Combines perceptual luminance, Sobel gradient edge awareness, optional
 * Gemini Vision coarse depth prior, and iterative edge-preserving bilateral passes.
 */
function computeDepthField(
  photo: DecodedSourcePhoto,
  gridSize: number,
  smoothing: number,
  invertPolarity: boolean,
  geminiPrior: Float32Array | null,
  geminiPriorSize: number,
): DepthFieldResult {
  const n = gridSize;
  const base = new Float32Array(n * n);
  const alpha = new Float32Array(n * n);

  const srcW = photo.width;
  const srcH = photo.height;
  const maxDim = Math.max(srcW, srcH);
  const offX = (maxDim - srcW) * 0.5;
  const offY = (maxDim - srcH) * 0.5;

  for (let y = 0; y < n; y++) {
    const sy = ((y + 0.5) / n) * maxDim - offY;
    for (let x = 0; x < n; x++) {
      const sx = ((x + 0.5) / n) * maxDim - offX;
      const idx = y * n + x;
      if (sx < 0 || sx >= srcW || sy < 0 || sy >= srcH) {
        base[idx] = 0;
        alpha[idx] = 0;
        continue;
      }
      const ix = Math.min(srcW - 1, Math.max(0, Math.floor(sx)));
      const iy = Math.min(srcH - 1, Math.max(0, Math.floor(sy)));
      const p4 = (iy * srcW + ix) * 4;
      const r = photo.rgba[p4] / 255;
      const g = photo.rgba[p4 + 1] / 255;
      const b = photo.rgba[p4 + 2] / 255;
      const a = photo.rgba[p4 + 3] / 255;
      const luma = 0.299 * r + 0.587 * g + 0.114 * b;
      const sat = Math.max(r, g, b) - Math.min(r, g, b);
      // Center-weighted gentle sculptural falloff so subjects pop forward
      const nx = (x / (n - 1)) * 2 - 1;
      const ny = (y / (n - 1)) * 2 - 1;
      const radial = Math.min(1, Math.hypot(nx, ny));
      const centerPrior = 1 - 0.18 * radial * radial;

      let d = clamp01((luma * 0.84 + sat * 0.16) * centerPrior);

      if (geminiPrior && geminiPriorSize >= 4) {
        const gx = (x / (n - 1)) * (geminiPriorSize - 1);
        const gy = (y / (n - 1)) * (geminiPriorSize - 1);
        const x0 = Math.floor(gx);
        const y0 = Math.floor(gy);
        const x1 = Math.min(geminiPriorSize - 1, x0 + 1);
        const y1 = Math.min(geminiPriorSize - 1, y0 + 1);
        const tx = gx - x0;
        const ty = gy - y0;
        const p00 = geminiPrior[y0 * geminiPriorSize + x0];
        const p10 = geminiPrior[y0 * geminiPriorSize + x1];
        const p01 = geminiPrior[y1 * geminiPriorSize + x0];
        const p11 = geminiPrior[y1 * geminiPriorSize + x1];
        const priorVal =
          (p00 * (1 - tx) + p10 * tx) * (1 - ty) + (p01 * (1 - tx) + p11 * tx) * ty;
        // Fuse semantic Gemini depth (65%) with local high-frequency detail (35%)
        d = clamp01(priorVal * 0.65 + d * 0.35);
      }

      base[idx] = d;
      alpha[idx] = a;
    }
  }

  // Sobel edge magnitude for edge-aware bilateral weighting
  const edge = new Float32Array(n * n);
  for (let y = 1; y < n - 1; y++) {
    for (let x = 1; x < n - 1; x++) {
      const tl = base[(y - 1) * n + (x - 1)];
      const tc = base[(y - 1) * n + x];
      const tr = base[(y - 1) * n + (x + 1)];
      const ml = base[y * n + (x - 1)];
      const mr = base[y * n + (x + 1)];
      const bl = base[(y + 1) * n + (x - 1)];
      const bc = base[(y + 1) * n + x];
      const br = base[(y + 1) * n + (x + 1)];
      const gx = -tl + tr - 2 * ml + 2 * mr - bl + br;
      const gy = -tl - 2 * tc - tr + bl + 2 * bc + br;
      edge[y * n + x] = Math.min(1, Math.hypot(gx, gy) * 0.5);
    }
  }

  // Edge-preserving bilateral filter passes
  let current: Float32Array<ArrayBufferLike> = base;
  const passes = Math.max(0, Math.round(smoothing * 4));
  const sigmaRange = 0.08 + smoothing * 0.16;
  const invTwoSigma2 = 1 / (2 * sigmaRange * sigmaRange);

  for (let p = 0; p < passes; p++) {
    const next = new Float32Array(n * n);
    for (let y = 0; y < n; y++) {
      for (let x = 0; x < n; x++) {
        const cIdx = y * n + x;
        const cVal = current[cIdx];
        if (alpha[cIdx] < 0.05) {
          next[cIdx] = 0;
          continue;
        }
        const edgeProtect = 1 + edge[cIdx] * 2.4;
        let wSum = 0;
        let vSum = 0;
        for (let ky = -1; ky <= 1; ky++) {
          const ny = Math.min(n - 1, Math.max(0, y + ky));
          for (let kx = -1; kx <= 1; kx++) {
            const nx = Math.min(n - 1, Math.max(0, x + kx));
            const kIdx = ny * n + nx;
            if (alpha[kIdx] < 0.05) continue;
            const spatial = kx === 0 && ky === 0 ? 2.0 : kx === 0 || ky === 0 ? 1.0 : 0.65;
            const diff = current[kIdx] - cVal;
            const rangeW = Math.exp(-diff * diff * invTwoSigma2 * edgeProtect);
            const w = spatial * rangeW;
            wSum += w;
            vSum += current[kIdx] * w;
          }
        }
        next[cIdx] = wSum > 0 ? vSum / wSum : cVal;
      }
    }
    current = next;
  }

  // Normalize contrast across opaque pixels and apply polarity
  let minD = 1;
  let maxD = 0;
  for (let i = 0; i < n * n; i++) {
    if (alpha[i] < 0.1) continue;
    if (current[i] < minD) minD = current[i];
    if (current[i] > maxD) maxD = current[i];
  }
  const span = Math.max(0.05, maxD - minD);
  const out = new Float32Array(n * n);
  for (let i = 0; i < n * n; i++) {
    if (alpha[i] < 0.1) {
      out[i] = 0;
      continue;
    }
    const norm = clamp01((current[i] - minD) / span);
    out[i] = invertPolarity ? 1 - norm : norm;
  }

  return { size: n, depth: out, alpha };
}

/** Build a clean indexed 3D relief TriangleMesh from a depth field. */
function buildReliefMesh(
  name: string,
  field: DepthFieldResult,
  reliefDepthMm: number,
  bgThreshold: number,
  placement: DepthPlacementMode,
): Mesh {
  const n = field.size;
  const depthScale = Math.max(0.06, Math.min(0.85, reliefDepthMm / 14));
  const vertexIndex = new Int32Array(n * n).fill(-1);
  const positions: number[] = [];

  for (let y = 0; y < n; y++) {
    const ny = 1 - (y / (n - 1)) * 2;
    for (let x = 0; x < n; x++) {
      const nx = (x / (n - 1)) * 2 - 1;
      const i = y * n + x;
      if (field.alpha[i] < 0.15) continue;
      if (placement === "fullDisc") {
        const r = Math.hypot(nx, ny);
        // Annular 24–58 mm disc safe zone ratio (24/60 = 0.40, 58/60 = 0.967)
        if (r < 0.39 || r > 0.97) continue;
      }
      const d = field.depth[i];
      if (d < bgThreshold) continue;
      const raised = (d - bgThreshold) / Math.max(0.05, 1 - bgThreshold);
      vertexIndex[i] = positions.length / 3;
      positions.push(nx, ny, raised * depthScale);
    }
  }

  const indices: number[] = [];
  for (let y = 0; y < n - 1; y++) {
    for (let x = 0; x < n - 1; x++) {
      const a = vertexIndex[y * n + x];
      const b = vertexIndex[y * n + (x + 1)];
      const c = vertexIndex[(y + 1) * n + x];
      const d = vertexIndex[(y + 1) * n + (x + 1)];
      if (a >= 0 && b >= 0 && c >= 0) {
        indices.push(a, c, b);
      }
      if (b >= 0 && c >= 0 && d >= 0) {
        indices.push(b, c, d);
      }
    }
  }

  if (indices.length < 3) {
    return {
      name,
      positions: new Float32Array(0),
      indices: new Uint32Array(0),
    };
  }

  return normalizeMesh({
    name,
    positions: Float32Array.from(positions),
    indices: Uint32Array.from(indices),
  });
}

function renderDepthCanvas(
  canvas: HTMLCanvasElement,
  photo: DecodedSourcePhoto,
  field: DepthFieldResult,
  mode: "depth" | "source",
  bgThreshold: number,
  placement: DepthPlacementMode,
): void {
  const size = 256;
  if (canvas.width !== size || canvas.height !== size) {
    canvas.width = size;
    canvas.height = size;
  }
  const ctx = canvas.getContext("2d");
  if (!ctx) return;
  ctx.fillStyle = "#08090d";
  ctx.fillRect(0, 0, size, size);

  if (mode === "source") {
    const off = document.createElement("canvas");
    off.width = photo.width;
    off.height = photo.height;
    const octx = off.getContext("2d");
    if (octx) {
      const imgData = octx.createImageData(photo.width, photo.height);
      imgData.data.set(photo.rgba);
      octx.putImageData(imgData, 0, 0);
      const scale = Math.min((size - 16) / photo.width, (size - 16) / photo.height);
      const w = photo.width * scale;
      const h = photo.height * scale;
      ctx.drawImage(off, (size - w) * 0.5, (size - h) * 0.5, w, h);
    }
    return;
  }

  const n = field.size;
  const img = ctx.createImageData(size, size);
  const out = img.data;
  for (let py = 0; py < size; py++) {
    const gy = Math.min(n - 1, Math.floor((py / size) * n));
    const ny = 1 - (py / (size - 1)) * 2;
    for (let px = 0; px < size; px++) {
      const gx = Math.min(n - 1, Math.floor((px / size) * n));
      const nx = (px / (size - 1)) * 2 - 1;
      const off4 = (py * size + px) * 4;
      const idx = gy * n + gx;

      const masked =
        field.alpha[idx] < 0.15 ||
        field.depth[idx] < bgThreshold ||
        (placement === "fullDisc" && (Math.hypot(nx, ny) < 0.39 || Math.hypot(nx, ny) > 0.97));

      if (masked) {
        out[off4] = 9;
        out[off4 + 1] = 11;
        out[off4 + 2] = 16;
        out[off4 + 3] = 255;
        continue;
      }

      const t = clamp01((field.depth[idx] - bgThreshold) / Math.max(0.05, 1 - bgThreshold));
      // Perceptual cyan-indigo-white depth ramp
      const r = Math.round(clamp01(t * t * 1.15) * 245);
      const g = Math.round(clamp01(0.15 + t * 0.85) * 245);
      const b = Math.round(clamp01(0.35 + t * 0.65) * 255);
      out[off4] = r;
      out[off4 + 1] = g;
      out[off4 + 2] = b;
      out[off4 + 3] = 255;
    }
  }
  ctx.putImageData(img, 0, 0);

  if (placement === "fullDisc") {
    ctx.strokeStyle = "rgba(56, 189, 248, 0.45)";
    ctx.setLineDash([4, 3]);
    ctx.lineWidth = 1;
    ctx.beginPath();
    ctx.arc(size / 2, size / 2, size * 0.485, 0, Math.PI * 2);
    ctx.stroke();
    ctx.beginPath();
    ctx.arc(size / 2, size / 2, size * 0.195, 0, Math.PI * 2);
    ctx.stroke();
    ctx.setLineDash([]);
  }
}

function renderReliefMeshCanvas(
  canvas: HTMLCanvasElement,
  mesh: Mesh,
  yawDeg: number,
  pitchDeg: number,
): void {
  const size = 256;
  if (canvas.width !== size || canvas.height !== size) {
    canvas.width = size;
    canvas.height = size;
  }
  const ctx = canvas.getContext("2d");
  if (!ctx) return;

  const img = ctx.createImageData(size, size);
  const data = img.data;
  for (let i = 0; i < size * size; i++) {
    const o = i * 4;
    data[o] = 9;
    data[o + 1] = 11;
    data[o + 2] = 16;
    data[o + 3] = 255;
  }

  if (mesh.indices.length < 3) {
    ctx.putImageData(img, 0, 0);
    return;
  }

  const zbuf = new Float32Array(size * size).fill(-1e9);
  const yaw = (yawDeg * Math.PI) / 180;
  const pitch = (pitchDeg * Math.PI) / 180;
  const cy = Math.cos(yaw);
  const sy = Math.sin(yaw);
  const cp = Math.cos(pitch);
  const sp = Math.sin(pitch);

  // Two-point holographic studio light
  const l1x = 0.42;
  const l1y = 0.56;
  const l1z = 0.71;
  const half = (size - 1) * 0.5;
  const scale = size * 0.42;
  const p = mesh.positions;
  const idx = mesh.indices;

  const vCount = p.length / 3;
  const tx = new Float32Array(vCount);
  const ty = new Float32Array(vCount);
  const tz = new Float32Array(vCount);
  for (let i = 0; i < vCount; i++) {
    const x = p[i * 3];
    const y = p[i * 3 + 1];
    const z = p[i * 3 + 2];
    const x1 = x * cy + z * sy;
    const z1 = -x * sy + z * cy;
    const y2 = y * cp - z1 * sp;
    const z2 = y * sp + z1 * cp;
    tx[i] = x1;
    ty[i] = y2;
    tz[i] = z2;
  }

  for (let t = 0; t < idx.length; t += 3) {
    const ia = idx[t];
    const ib = idx[t + 1];
    const ic = idx[t + 2];
    const ax = tx[ia], ay = ty[ia], az = tz[ia];
    const bx = tx[ib], by = ty[ib], bz = tz[ib];
    const cx = tx[ic], cyv = ty[ic], cz = tz[ic];

    const e1x = bx - ax, e1y = by - ay, e1z = bz - az;
    const e2x = cx - ax, e2y = cyv - ay, e2z = cz - az;
    let nx = e1y * e2z - e1z * e2y;
    let ny = e1z * e2x - e1x * e2z;
    let nz = e1x * e2y - e1y * e2x;
    const nLen = Math.hypot(nx, ny, nz);
    if (nLen < 1e-8) continue;
    nx /= nLen;
    ny /= nLen;
    nz /= nLen;
    if (nz < 0) {
      nx = -nx;
      ny = -ny;
      nz = -nz;
    }

    const diff = Math.max(0, nx * l1x + ny * l1y + nz * l1z);
    const spec = Math.pow(Math.max(0, (nx * l1x + ny * l1y + (nz + 1) * 0.5 * l1z) / 1.25), 8);
    const shade = Math.min(1, 0.2 + 0.62 * diff + 0.35 * spec);

    const sx0 = half + ax * scale;
    const sy0 = half - ay * scale;
    const sx1 = half + bx * scale;
    const sy1 = half - by * scale;
    const sx2 = half + cx * scale;
    const sy2 = half - cyv * scale;

    const minX = Math.max(0, Math.floor(Math.min(sx0, sx1, sx2)));
    const maxX = Math.min(size - 1, Math.ceil(Math.max(sx0, sx1, sx2)));
    const minY = Math.max(0, Math.floor(Math.min(sy0, sy1, sy2)));
    const maxY = Math.min(size - 1, Math.ceil(Math.max(sy0, sy1, sy2)));

    const denom = (sy1 - sy2) * (sx0 - sx2) + (sx2 - sx1) * (sy0 - sy2);
    if (Math.abs(denom) < 1e-6) continue;
    const invD = 1 / denom;

    // Subtle iridescent cyan-silver hologram tint based on surface normal
    const cr = Math.min(255, Math.round((150 + nx * 65 + spec * 90) * shade));
    const cg = Math.min(255, Math.round((215 + ny * 32 + spec * 55) * shade));
    const cb = Math.min(255, Math.round((245 + nz * 20) * shade));

    for (let py = minY; py <= maxY; py++) {
      for (let px = minX; px <= maxX; px++) {
        const w0 = ((sy1 - sy2) * (px - sx2) + (sx2 - sx1) * (py - sy2)) * invD;
        const w1 = ((sy2 - sy0) * (px - sx2) + (sx0 - sx2) * (py - sy2)) * invD;
        const w2 = 1 - w0 - w1;
        if (w0 < -1e-4 || w1 < -1e-4 || w2 < -1e-4) continue;
        const zz = w0 * az + w1 * bz + w2 * cz;
        const off = py * size + px;
        if (zz > zbuf[off]) {
          zbuf[off] = zz;
          const o4 = off * 4;
          data[o4] = cr;
          data[o4 + 1] = cg;
          data[o4 + 2] = cb;
          data[o4 + 3] = 255;
        }
      }
    }
  }

  ctx.putImageData(img, 0, 0);
}

async function requestGeminiDepthBoost(
  photo: DecodedSourcePhoto,
  geminiKey: string,
  signal: AbortSignal,
): Promise<{ grid: Float32Array; size: number }> {
  const down = document.createElement("canvas");
  down.width = 256;
  down.height = 256;
  const ctx = down.getContext("2d");
  if (!ctx) throw new Error("Canvas 2D unavailable.");
  const srcCanvas = document.createElement("canvas");
  srcCanvas.width = photo.width;
  srcCanvas.height = photo.height;
  const sctx = srcCanvas.getContext("2d");
  if (!sctx) throw new Error("Canvas 2D unavailable.");
  const id = sctx.createImageData(photo.width, photo.height);
  id.data.set(photo.rgba);
  sctx.putImageData(id, 0, 0);
  ctx.fillStyle = "#000000";
  ctx.fillRect(0, 0, 256, 256);
  const scale = Math.min(256 / photo.width, 256 / photo.height);
  const w = photo.width * scale;
  const h = photo.height * scale;
  ctx.drawImage(srcCanvas, (256 - w) * 0.5, (256 - h) * 0.5, w, h);

  const b64 = down.toDataURL("image/jpeg", 0.82).split(",")[1] ?? "";
  const url = `https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent?key=${encodeURIComponent(geminiKey)}`;

  const res = await fetch(url, {
    method: "POST",
    signal,
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      contents: [
        {
          parts: [
            {
              text: "Estimate a 12x12 foreground-to-background depth map for this image for 3D bas-relief engraving. Return strictly JSON: {\"grid\": [[int 0..100, 12 cols], ... 12 rows]} where 100 is closest foreground subject and 0 is distant background.",
            },
            {
              inline_data: {
                mime_type: "image/jpeg",
                data: b64,
              },
            },
          ],
        },
      ],
      generationConfig: {
        responseMimeType: "application/json",
        temperature: 0.1,
      },
    }),
  });

  if (!res.ok) {
    const errText = await res.text().catch(() => "");
    throw new Error(
      redactSecret(`Gemini Depth Boost returned ${res.status}: ${errText.slice(0, 160)}`, geminiKey),
    );
  }

  const json = (await res.json()) as {
    candidates?: Array<{ content?: { parts?: Array<{ text?: string }> } }>;
  };
  const rawText = json.candidates?.[0]?.content?.parts?.[0]?.text ?? "";
  const match = rawText.match(/\{[\s\S]*\}/);
  if (!match) throw new Error("Gemini returned an unreadable depth grid.");
  const parsed = JSON.parse(match[0]) as { grid?: number[][] };
  if (!Array.isArray(parsed.grid) || parsed.grid.length < 4) {
    throw new Error("Gemini depth grid was empty.");
  }

  const size = parsed.grid.length;
  const flat = new Float32Array(size * size);
  for (let y = 0; y < size; y++) {
    const row = parsed.grid[y] ?? [];
    for (let x = 0; x < size; x++) {
      const v = Number(row[x] ?? 0);
      flat[y * size + x] = clamp01(Number.isFinite(v) ? v / 100 : 0);
    }
  }
  return { grid: flat, size };
}

export function DepthHologramModal({
  open,
  onClose,
  onOpenSettings,
  onEnqueueJob,
  onUpdateJob,
  onAddReliefMesh,
}: DepthHologramModalProps) {
  const [photo, setPhoto] = useState<DecodedSourcePhoto | null>(null);
  const [leftView, setLeftView] = useState<"depth" | "source">("depth");
  const [reliefDepthMm, setReliefDepthMm] = useState(4.5);
  const [bgThreshold, setBgThreshold] = useState(0.16);
  const [smoothing, setSmoothing] = useState(0.38);
  const [invertPolarity, setInvertPolarity] = useState(false);
  const [placement, setPlacement] = useState<DepthPlacementMode>("ring");
  const [gridResolution, setGridResolution] = useState<64 | 96 | 128>(
    () => loadDepthModelPrefs().defaultResolution,
  );
  const [dragTargeted, setDragTargeted] = useState(false);
  const [errorText, setErrorText] = useState<string | null>(null);

  const [geminiPrior, setGeminiPrior] = useState<{ grid: Float32Array; size: number } | null>(null);
  const [boostBusy, setBoostBusy] = useState(false);
  const [hasGeminiKey, setHasGeminiKey] = useState(false);
  // Settings → Depth Models "Enable Gemini Vision depth boost automatically when available".
  const [autoGeminiBoost, setAutoGeminiBoost] = useState<boolean>(
    () => loadDepthModelPrefs().preferGeminiBoost,
  );

  // Interactive 3D relief orbit preview state
  const [orbitYaw, setOrbitYaw] = useState(24);
  const [orbitPitch, setOrbitPitch] = useState(18);
  const dragRef = useRef<{ x: number; y: number; yaw: number; pitch: number } | null>(null);
  const abortRef = useRef<AbortController | null>(null);
  /** Bumped per Gemini boost run and per new photo, so a superseded run never applies its prior. */
  const boostRunRef = useRef(0);
  /** Bumped per photo load, so a slower, older decode never replaces a newer photo. */
  const photoLoadRef = useRef(0);
  const openRef = useRef(open);
  /** Latest loaded photo, so the open effect can tell a fresh session from a reopen. */
  const photoRef = useRef<DecodedSourcePhoto | null>(null);
  const fileInputRef = useRef<HTMLInputElement | null>(null);
  const leftCanvasRef = useRef<HTMLCanvasElement | null>(null);
  const rightCanvasRef = useRef<HTMLCanvasElement | null>(null);

  useEffect(() => {
    photoRef.current = photo;
  }, [photo]);

  useEffect(() => {
    openRef.current = open;
    if (open) {
      // The dialog stays mounted, so re-read the Settings → Depth Models defaults on every open.
      const depthPrefs = loadDepthModelPrefs();
      // Keep the grid the user picked for a photo that is still loaded; the default applies to a fresh session.
      if (!photoRef.current) setGridResolution(depthPrefs.defaultResolution);
      setAutoGeminiBoost(depthPrefs.preferGeminiBoost);
      setHasGeminiKey(Boolean(loadStoredApiKeys().gemini));
      setErrorText(null);
    } else {
      abortRef.current?.abort();
    }
  }, [open]);

  const runGeminiDepthBoost = useCallback(
    async (target: DecodedSourcePhoto) => {
      const key = loadStoredApiKeys().gemini;
      if (!key) {
        setErrorText("Add a Gemini API key in Settings → AI & APIs to enable Vision Depth Boost.");
        return;
      }
      abortRef.current?.abort();
      const ctrl = new AbortController();
      abortRef.current = ctrl;
      const runId = ++boostRunRef.current;
      setBoostBusy(true);
      setErrorText(null);
      const jobId = `gemini-depth-${Date.now().toString(36)}`;
      onEnqueueJob?.({
        id: jobId,
        kind: "photo3D",
        title: `Gemini Depth Boost · ${target.name}`,
        detail: "Requesting semantic depth prior…",
        status: "running",
        progress: 40,
      });

      try {
        const prior = await requestGeminiDepthBoost(target, key, ctrl.signal);
        if (runId !== boostRunRef.current) {
          // A newer photo replaced this one while the request was in flight.
          onUpdateJob?.(jobId, { status: "cancelled", detail: "Cancelled" });
          return;
        }
        setGeminiPrior(prior);
        onUpdateJob?.(jobId, {
          status: "done",
          progress: 100,
          detail: "Fused Gemini Vision depth with local edge relief",
        });
      } catch (err) {
        if ((err as Error).name === "AbortError") {
          onUpdateJob?.(jobId, { status: "cancelled", detail: "Cancelled" });
        } else {
          const msg = err instanceof Error ? err.message : "Gemini Depth Boost failed.";
          if (runId === boostRunRef.current) setErrorText(msg);
          onUpdateJob?.(jobId, { status: "failed", error: msg, detail: msg });
        }
      } finally {
        if (runId === boostRunRef.current) setBoostBusy(false);
      }
    },
    [onEnqueueJob, onUpdateJob],
  );

  const handleLoadBlob = useCallback(
    async (file: File | Blob, fallbackName = "Photo Relief") => {
      const loadId = ++photoLoadRef.current;
      setErrorText(null);
      setGeminiPrior(null);
      // A new photo supersedes any Gemini boost still running for the previous one.
      boostRunRef.current += 1;
      abortRef.current?.abort();
      setBoostBusy(false);
      const jobId = `photo3d-${Date.now().toString(36)}`;
      onEnqueueJob?.({
        id: jobId,
        kind: "photo3D",
        title: `Photo → 3D · ${fallbackName}`,
        detail: "Estimating Sobel/bilateral depth…",
        status: "running",
        progress: 30,
      });
      try {
        const decoded = await decodeImageFileToSource(file, fallbackName);
        if (loadId !== photoLoadRef.current) {
          onUpdateJob?.(jobId, { status: "cancelled", detail: "Superseded by a newer photo" });
          return;
        }
        // A boost started while this photo decoded was for the previous photo: supersede it too.
        boostRunRef.current += 1;
        abortRef.current?.abort();
        setGeminiPrior(null);
        setBoostBusy(false);
        setPhoto(decoded);
        onUpdateJob?.(jobId, {
          status: "done",
          progress: 100,
          detail: `${decoded.width}×${decoded.height} depth relief ready`,
        });
        // Settings → Depth Models: fuse the Gemini Vision depth prior automatically when a key is
        // saved. Skipped when the dialog closed while the photo was decoding.
        if (autoGeminiBoost && openRef.current && loadStoredApiKeys().gemini) {
          void runGeminiDepthBoost(decoded);
        }
      } catch (err) {
        if (loadId !== photoLoadRef.current) {
          onUpdateJob?.(jobId, { status: "cancelled", detail: "Superseded by a newer photo" });
          return;
        }
        const msg = err instanceof Error ? err.message : "Could not load photo.";
        setErrorText(msg);
        onUpdateJob?.(jobId, { status: "failed", progress: 0, error: msg, detail: msg });
      }
    },
    [onEnqueueJob, onUpdateJob, autoGeminiBoost, runGeminiDepthBoost],
  );

  // Paste photo directly from clipboard while modal is open
  useEffect(() => {
    if (!open) return;
    const onPaste = (e: ClipboardEvent) => {
      const items = e.clipboardData?.items;
      if (!items) return;
      for (const item of Array.from(items)) {
        if (item.type.startsWith("image/")) {
          const blob = item.getAsFile();
          if (blob) {
            e.preventDefault();
            void handleLoadBlob(blob, "Clipboard Photo");
            return;
          }
        }
      }
    };
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === "Escape") onClose();
    };
    window.addEventListener("paste", onPaste);
    window.addEventListener("keydown", onKeyDown);
    return () => {
      window.removeEventListener("paste", onPaste);
      window.removeEventListener("keydown", onKeyDown);
    };
  }, [open, onClose, handleLoadBlob]);

  const depthField = useMemo(() => {
    if (!photo) return null;
    return computeDepthField(
      photo,
      gridResolution,
      smoothing,
      invertPolarity,
      geminiPrior?.grid ?? null,
      geminiPrior?.size ?? 0,
    );
  }, [photo, gridResolution, smoothing, invertPolarity, geminiPrior]);

  const reliefMesh = useMemo(() => {
    if (!photo || !depthField) return null;
    return buildReliefMesh(photo.name, depthField, reliefDepthMm, bgThreshold, placement);
  }, [photo, depthField, reliefDepthMm, bgThreshold, placement]);

  useEffect(() => {
    if (!photo || !depthField || !leftCanvasRef.current) return;
    renderDepthCanvas(
      leftCanvasRef.current,
      photo,
      depthField,
      leftView,
      bgThreshold,
      placement,
    );
  }, [open, photo, depthField, leftView, bgThreshold, placement]);

  useEffect(() => {
    if (!reliefMesh || !rightCanvasRef.current) return;
    renderReliefMeshCanvas(rightCanvasRef.current, reliefMesh, orbitYaw, orbitPitch);
  }, [open, reliefMesh, orbitYaw, orbitPitch]);

  if (!open) return null;

  const triCount = reliefMesh ? Math.floor(reliefMesh.indices.length / 3) : 0;

  const handleGeminiDepthBoost = async () => {
    if (!photo || boostBusy) return;
    await runGeminiDepthBoost(photo);
  };

  const handlePasteButton = async () => {
    setErrorText(null);
    if (!navigator.clipboard?.read) {
      setErrorText("Press Ctrl+V / ⌘V to paste an image from your clipboard.");
      return;
    }
    try {
      const items = await navigator.clipboard.read();
      for (const item of items) {
        const imageType = item.types.find((t) => t.startsWith("image/"));
        if (imageType) {
          const blob = await item.getType(imageType);
          await handleLoadBlob(blob, "Clipboard Photo");
          return;
        }
      }
      setErrorText("No image found on clipboard.");
    } catch {
      setErrorText("Clipboard read blocked — press Ctrl+V / ⌘V directly in this dialog.");
    }
  };

  const handleAddToDisc = () => {
    if (!photo || !reliefMesh || triCount === 0) return;
    const previewDataUrl = rightCanvasRef.current?.toDataURL("image/png") ?? photo.dataUrl;
    const objText = meshToObjText(reliefMesh);
    onAddReliefMesh(photo.name, reliefMesh, previewDataUrl, {
      placement,
      reliefDepthMm,
      objText,
    });
    onClose();
  };

  return (
    <div
      className="modal-backdrop"
      role="dialog"
      aria-modal="true"
      aria-label="Photo to 3D Hologram"
      onMouseDown={(e) => {
        if (e.target === e.currentTarget) onClose();
      }}
    >
      <div
        className="modal-card"
        style={{
          width: "min(680px, 94vw)",
          maxHeight: "90vh",
        }}
      >
        {/* Header */}
        <div className="modal-header" style={{ flexShrink: 0 }}>
          <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
            <IconMagicWand size={16} className="accent-icon" />
            <h2 style={{ margin: 0, fontSize: 15, fontWeight: 600 }}>Create 3D Hologram</h2>
          </div>
          <button type="button" className="icon-btn" onClick={onClose} aria-label="Close">
            <IconClose />
          </button>
        </div>

        {/* Body */}
        <div
          style={{
            padding: 16,
            display: "flex",
            flexDirection: "column",
            gap: 14,
            overflowY: "auto",
          }}
        >
          {/* Dropzone / Photo Picker */}
          <input
            ref={fileInputRef}
            type="file"
            accept="image/png,image/jpeg,image/webp,image/gif"
            style={{ display: "none" }}
            onChange={(e) => {
              const file = e.target.files?.[0];
              if (file) void handleLoadBlob(file, file.name);
              e.target.value = "";
            }}
          />

          <div
            onDragOver={(e) => {
              e.preventDefault();
              setDragTargeted(true);
            }}
            onDragLeave={() => setDragTargeted(false)}
            onDrop={(e) => {
              e.preventDefault();
              setDragTargeted(false);
              const file = e.dataTransfer.files?.[0];
              if (file && file.type.startsWith("image/")) {
                void handleLoadBlob(file, file.name);
              } else {
                setErrorText("Drop a PNG, JPEG, or WebP photo.");
              }
            }}
            style={{
              display: "flex",
              alignItems: "center",
              justifyContent: "space-between",
              gap: 12,
              padding: photo ? "10px 12px" : "22px 16px",
              borderRadius: 10,
              background: dragTargeted ? "var(--accent-soft)" : "var(--panel-2)",
              border: `1px ${photo ? "solid" : "dashed"} ${
                dragTargeted ? "var(--accent)" : "var(--border-strong)"
              }`,
            }}
          >
            <div style={{ display: "flex", alignItems: "center", gap: 10, minWidth: 0 }}>
              <IconImage size={18} className="accent-icon" />
              <div style={{ display: "flex", flexDirection: "column", gap: 2, minWidth: 0 }}>
                <span
                  style={{
                    fontSize: 13,
                    fontWeight: 500,
                    overflow: "hidden",
                    textOverflow: "ellipsis",
                    whiteSpace: "nowrap",
                  }}
                >
                  {photo
                    ? `${photo.name} (${photo.width}×${photo.height})`
                    : "Drop a PNG, JPG, or WebP photo, paste (Ctrl+V), or choose a file"}
                </span>
                <span style={{ fontSize: 11.5, color: "var(--muted)" }}>
                  {boostBusy
                    ? "Sending photo to Gemini Vision for depth boost…"
                    : geminiPrior
                      ? "Gemini Vision depth boost fused with local edge-aware bilateral relief"
                      : autoGeminiBoost && hasGeminiKey
                        ? "Local Sobel depth estimation — auto boost sends each photo to Gemini Vision"
                        : "Local Sobel edge-aware bilateral depth estimation — instant & private"}
                </span>
              </div>
            </div>

            <div style={{ display: "flex", alignItems: "center", gap: 6, flexShrink: 0 }}>
              <button
                type="button"
                className="btn btn-compact"
                onClick={() => void handlePasteButton()}
              >
                Paste
              </button>
              <button
                type="button"
                className="btn btn-compact"
                onClick={() => fileInputRef.current?.click()}
              >
                {photo ? "Replace" : "Choose Photo"}
              </button>
            </div>
          </div>

          {errorText && <div className="notice notice-warn">{errorText}</div>}

          {/* Side-by-side Live Previews */}
          {photo && (
            <div
              style={{
                display: "grid",
                gridTemplateColumns: "1fr 1fr",
                gap: 12,
              }}
            >
              {/* Left: Source / Depth Map */}
              <div
                style={{
                  display: "flex",
                  flexDirection: "column",
                  gap: 6,
                }}
              >
                <div
                  style={{
                    display: "flex",
                    alignItems: "center",
                    justifyContent: "space-between",
                  }}
                >
                  <span style={{ fontSize: 12, fontWeight: 500, color: "var(--muted)" }}>
                    {leftView === "depth" ? "Estimated Depth Map" : "Source Photo"}
                  </span>
                  <div className="segmented" style={{ width: 132 }}>
                    <button
                      type="button"
                      className={`btn btn-compact ${leftView === "depth" ? "btn-active" : ""}`}
                      onClick={() => setLeftView("depth")}
                    >
                      Depth
                    </button>
                    <button
                      type="button"
                      className={`btn btn-compact ${leftView === "source" ? "btn-active" : ""}`}
                      onClick={() => setLeftView("source")}
                    >
                      Source
                    </button>
                  </div>
                </div>
                <canvas
                  ref={leftCanvasRef}
                  width={256}
                  height={256}
                  style={{
                    width: "100%",
                    aspectRatio: "1 / 1",
                    borderRadius: 10,
                    background: "#08090d",
                    border: "1px solid var(--border)",
                  }}
                />
              </div>

              {/* Right: Interactive 3D Shaded Relief Mesh */}
              <div
                style={{
                  display: "flex",
                  flexDirection: "column",
                  gap: 6,
                }}
              >
                <div
                  style={{
                    display: "flex",
                    alignItems: "center",
                    justifyContent: "space-between",
                  }}
                >
                  <span style={{ fontSize: 12, fontWeight: 500, color: "var(--muted)" }}>
                    3D Relief Preview · Drag to orbit
                  </span>
                  <button
                    type="button"
                    className="btn btn-compact"
                    onClick={() => {
                      setOrbitYaw(24);
                      setOrbitPitch(18);
                    }}
                    title="Reset orbit angle"
                  >
                    <IconReset size={11} />
                  </button>
                </div>
                <canvas
                  ref={rightCanvasRef}
                  width={256}
                  height={256}
                  onPointerDown={(e) => {
                    e.currentTarget.setPointerCapture(e.pointerId);
                    dragRef.current = {
                      x: e.clientX,
                      y: e.clientY,
                      yaw: orbitYaw,
                      pitch: orbitPitch,
                    };
                  }}
                  onPointerMove={(e) => {
                    const st = dragRef.current;
                    if (!st) return;
                    const dx = e.clientX - st.x;
                    const dy = e.clientY - st.y;
                    setOrbitYaw(Math.max(-85, Math.min(85, st.yaw + dx * 0.55)));
                    setOrbitPitch(Math.max(-75, Math.min(75, st.pitch + dy * 0.55)));
                  }}
                  onPointerUp={() => {
                    dragRef.current = null;
                  }}
                  style={{
                    width: "100%",
                    aspectRatio: "1 / 1",
                    borderRadius: 10,
                    background: "#08090d",
                    border: "1px solid var(--border)",
                    cursor: "grab",
                    touchAction: "none",
                  }}
                />
              </div>
            </div>
          )}

          {/* Relief Tuning Controls (shown once a photo is loaded, matching macOS) */}
          {photo && (
          <div
            style={{
              padding: 12,
              borderRadius: "var(--radius-card)",
              background: "var(--panel-2)",
              border: "1px solid var(--border)",
              display: "flex",
              flexDirection: "column",
              gap: 10,
            }}
          >
            <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 14 }}>
              <div className="field-row">
                <div className="field-header">
                  <span>Relief Depth</span>
                  <strong>{reliefDepthMm.toFixed(1)} mm</strong>
                </div>
                <input
                  type="range"
                  min={1}
                  max={12}
                  step={0.5}
                  value={reliefDepthMm}
                  onChange={(e) => setReliefDepthMm(Number(e.target.value))}
                />
              </div>

              <div className="field-row">
                <div className="field-header">
                  <span>Background Threshold</span>
                  <strong>{Math.round(bgThreshold * 100)}%</strong>
                </div>
                <input
                  type="range"
                  min={0}
                  max={0.85}
                  step={0.01}
                  value={bgThreshold}
                  onChange={(e) => setBgThreshold(Number(e.target.value))}
                />
              </div>

              <div className="field-row">
                <div className="field-header">
                  <span>Surface Smoothing</span>
                  <strong>{Math.round(smoothing * 100)}%</strong>
                </div>
                <input
                  type="range"
                  min={0}
                  max={1}
                  step={0.05}
                  value={smoothing}
                  onChange={(e) => setSmoothing(Number(e.target.value))}
                />
              </div>

              <div className="field-row">
                <div className="field-header">
                  <span>Placement</span>
                  <strong>{placement === "fullDisc" ? "Full Disc" : "Ring"}</strong>
                </div>
                <div className="segmented">
                  <button
                    type="button"
                    className={`btn btn-compact ${placement === "ring" ? "btn-active" : ""}`}
                    onClick={() => setPlacement("ring")}
                  >
                    Ring
                  </button>
                  <button
                    type="button"
                    className={`btn btn-compact ${placement === "fullDisc" ? "btn-active" : ""}`}
                    onClick={() => setPlacement("fullDisc")}
                  >
                    Full Disc
                  </button>
                </div>
              </div>
            </div>

            <div
              style={{
                display: "flex",
                alignItems: "center",
                justifyContent: "space-between",
                gap: 10,
                flexWrap: "wrap",
                paddingTop: 4,
              }}
            >
              <label className="checkbox-row">
                <input
                  type="checkbox"
                  checked={invertPolarity}
                  onChange={(e) => setInvertPolarity(e.target.checked)}
                />
                <span>Invert Polarity</span>
              </label>

              <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
                <span style={{ fontSize: 11.5, color: "var(--muted)" }}>Grid</span>
                <div className="segmented segmented-3" style={{ width: 156 }}>
                  {([64, 96, 128] as const).map((res) => (
                    <button
                      key={res}
                      type="button"
                      className={`btn btn-compact ${gridResolution === res ? "btn-active" : ""}`}
                      onClick={() => setGridResolution(res)}
                    >
                      {res}
                    </button>
                  ))}
                </div>
              </div>

              {hasGeminiKey ? (
                <button
                  type="button"
                  className="btn btn-compact"
                  disabled={!photo || boostBusy}
                  onClick={() => void handleGeminiDepthBoost()}
                >
                  <IconSparkles size={12} className="accent-icon" />
                  <span>{boostBusy ? "Boosting…" : geminiPrior ? "Re-run Gemini Boost" : "Gemini Depth Boost"}</span>
                </button>
              ) : (
                onOpenSettings && (
                  <button
                    type="button"
                    className="btn btn-compact"
                    onClick={onOpenSettings}
                    title="Configure Gemini API key for optional Vision depth boost"
                  >
                    <IconSparkles size={12} />
                    <span>Enable Gemini Boost…</span>
                  </button>
                )
              )}
            </div>
          </div>
          )}
        </div>

        {/* Footer */}
        <div className="modal-footer burn-mac-footer">
          <span style={{ fontSize: 12, color: "var(--muted)", fontVariantNumeric: "tabular-nums" }}>
            {photo
              ? triCount > 0
                ? `${triCount.toLocaleString()} triangles ready`
                : "Threshold cut all geometry — lower Background Threshold"
              : "Pick or paste a photo to generate a 3D relief mesh"}
          </span>

          <div className="burn-mac-footer-right">
            <button type="button" className="btn" onClick={onClose}>
              Cancel
            </button>
            <button
              type="button"
              className="btn btn-primary"
              disabled={!photo || triCount === 0}
              onClick={handleAddToDisc}
            >
              <IconPlusCircle size={13} />
              <span>Add to Disc</span>
            </button>
          </div>
        </div>
      </div>
    </div>
  );
}
