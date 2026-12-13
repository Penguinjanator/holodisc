import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type ChangeEvent,
  type CSSProperties,
} from "react";
import {
  buildExtendedShapeMesh,
  EXTENDED_SHAPES,
  type ExtendedShapeId,
} from "../lib/opticalParity";
import type { StudioDocument } from "../lib/studioTypes";
import {
  IconClose,
  IconDisc,
  IconFilePdf,
  IconImage,
  IconImport,
  IconPause,
  IconPlay,
  IconPrinter,
  IconReset,
  IconTrash,
} from "./Icons";

export type ZoetropePreviewMode = "strobeLocked" | "rawSpin" | "cutGuides";
export type ZoetropeStockPreset = "verbatim" | "standard" | "sticker" | "custom";
export type ZoetropeArtPreset = "cosmicOrbit" | "sacredMandala" | "sculpted3DSpin" | "wavePulse";
export type ZoetropeSourceKind = "preset" | "activeProject" | "importedStrip";
export type ZoetropePaletteId =
  | "obsidianGold"
  | "holographicPrism"
  | "highContrastInk"
  | "neonCyber"
  | "inkSaverMinimal";
export type ZoetropeSpinDirection = "cw" | "ccw";
export type ZoetropePaperSize = "usLetter" | "a4";
export type ZoetropeSheetLayout = "oneUp" | "twoUp";

export interface ZoetropeDecalModalProps {
  open: boolean;
  document?: StudioDocument;
  onClose: () => void;
  onStatusMessage?: (message: string) => void;
}

interface PaletteColors {
  label: string;
  bg: string;
  ringBg: string;
  primary: string;
  secondary: string;
  accent: string;
  ink: string;
  guide: string;
  lightBg: boolean;
}

const PALETTES: Record<ZoetropePaletteId, PaletteColors> = {
  obsidianGold: {
    label: "Obsidian Gold",
    bg: "#0b0b10",
    ringBg: "#12121a",
    primary: "#f5c451",
    secondary: "#f3ede2",
    accent: "#d99b26",
    ink: "#f5efe6",
    guide: "rgba(245, 196, 81, 0.55)",
    lightBg: false,
  },
  holographicPrism: {
    label: "Holographic Prism",
    bg: "#070912",
    ringBg: "#0e1222",
    primary: "#38bdf8",
    secondary: "#f472b6",
    accent: "#fbbf24",
    ink: "#eef6ff",
    guide: "rgba(56, 189, 248, 0.6)",
    lightBg: false,
  },
  highContrastInk: {
    label: "High-Contrast Ink",
    bg: "#070708",
    ringBg: "#111114",
    primary: "#ffffff",
    secondary: "#ff4d3d",
    accent: "#d4d4dc",
    ink: "#ffffff",
    guide: "rgba(255, 77, 61, 0.65)",
    lightBg: false,
  },
  neonCyber: {
    label: "Neon Cyber",
    bg: "#080c1c",
    ringBg: "#101833",
    primary: "#22d3ee",
    secondary: "#f43f5e",
    accent: "#a3e635",
    ink: "#e0f7ff",
    guide: "rgba(34, 211, 238, 0.65)",
    lightBg: false,
  },
  inkSaverMinimal: {
    label: "Ink-Saver Minimal",
    bg: "#ffffff",
    ringBg: "#f5f6f8",
    primary: "#141418",
    secondary: "#0ea5e9",
    accent: "#52525b",
    ink: "#141418",
    guide: "rgba(14, 165, 233, 0.7)",
    lightBg: true,
  },
};

const RPM_PRESETS: ReadonlyArray<{
  rpm: number;
  label: string;
  suggestedFps: number;
  suggestedFrames: number;
}> = [
  { rpm: 33.33, label: "33", suggestedFps: 30, suggestedFrames: 18 },
  { rpm: 45, label: "45", suggestedFps: 30, suggestedFrames: 20 },
  { rpm: 78, label: "78", suggestedFps: 30, suggestedFrames: 23 },
  { rpm: 120, label: "120", suggestedFps: 30, suggestedFrames: 15 },
  { rpm: 300, label: "300", suggestedFps: 60, suggestedFrames: 12 },
];

const FPS_PRESETS = [24, 30, 60, 120] as const;
const STANDARD_SHUTTERS = [60, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];

const DISC_OUTER_DIAMETER_MM = 120.0;
const DISC_OUTER_RADIUS_MM = 60.0;
const SPINDLE_HOLE_DIAMETER_MM = 15.0;
const SPINDLE_HOLE_RADIUS_MM = SPINDLE_HOLE_DIAMETER_MM * 0.5;
const DIRECT_DISC_600_DPI_PX = Math.round((DISC_OUTER_DIAMETER_MM / 25.4) * 600); // 2835

interface StockGeometry {
  label: string;
  shortLabel: string;
  innerDiameterMm: number;
  outerDiameterMm: number;
  innerRadiusMm: number;
  outerRadiusMm: number;
  radialWidthMm: number;
}

interface TrackBands {
  strobeRim: [number, number] | null;
  outerTrack: [number, number];
  middleTrack: [number, number] | null;
  hubBadge: [number, number] | null;
}

interface DecalWarning {
  id: string;
  severity: "caution" | "info";
  message: string;
}

interface ImportedFrameBitmap {
  id: string;
  name: string;
  image: HTMLImageElement | HTMLCanvasElement;
}

interface DecalRenderConfig {
  title: string;
  subtitle: string;
  stock: StockGeometry;
  spinDirection: ZoetropeSpinDirection;
  rpm: number;
  targetFps: number;
  frameCount: number;
  sourceKind: ZoetropeSourceKind;
  artPreset: ZoetropeArtPreset;
  sculptedShape: ExtendedShapeId;
  palette: ZoetropePaletteId;
  includeOuterStrobeRim: boolean;
  includeMiddleRing: boolean;
  includeHubBadge: boolean;
  includeCutGuides: boolean;
  includeBleed: boolean;
  showFrameNumbers: boolean;
  showDiscSilhouette: boolean;
  paperSize: ZoetropePaperSize;
  sheetLayout: ZoetropeSheetLayout;
}

function resolveStockGeometry(
  preset: ZoetropeStockPreset,
  customInnerMm: number,
  customOuterMm: number,
): StockGeometry {
  let inner = 22.0;
  let outer = 118.0;
  let label = "Verbatim Printable (22–118 mm)";
  let shortLabel = "Verbatim 22–118";

  if (preset === "standard") {
    inner = 40.0;
    outer = 118.0;
    label = "Standard Hub (40–118 mm)";
    shortLabel = "Standard 40–118";
  } else if (preset === "sticker") {
    inner = 15.0;
    outer = 118.0;
    label = "Full Sticker (15–118 mm)";
    shortLabel = "Sticker 15–118";
  } else if (preset === "custom") {
    const a = Math.min(119.0, Math.max(15.0, Number.isFinite(customInnerMm) ? customInnerMm : 22.0));
    const b = Math.min(119.0, Math.max(15.0, Number.isFinite(customOuterMm) ? customOuterMm : 118.0));
    let lo = Math.min(a, b);
    let hi = Math.max(a, b);
    if (hi - lo < 4.0) {
      if (lo + 4.0 <= 119.0) hi = lo + 4.0;
      else {
        hi = 119.0;
        lo = 115.0;
      }
    }
    inner = lo;
    outer = hi;
    label = `Custom (${inner.toFixed(1)}–${outer.toFixed(1)} mm)`;
    shortLabel = `Custom ${Math.round(inner)}–${Math.round(outer)}`;
  }

  return {
    label,
    shortLabel,
    innerDiameterMm: inner,
    outerDiameterMm: outer,
    innerRadiusMm: inner * 0.5,
    outerRadiusMm: outer * 0.5,
    radialWidthMm: Math.max(0, (outer - inner) * 0.5),
  };
}

function computeTrackBands(
  stock: StockGeometry,
  includeOuterStrobeRim: boolean,
  includeMiddleRing: boolean,
  includeHubBadge: boolean,
): TrackBands {
  const rIn = stock.innerRadiusMm;
  const rOut = stock.outerRadiusMm;
  const totalWidth = Math.max(2.0, rOut - rIn);

  let workOuter = rOut - Math.min(0.4, totalWidth * 0.04);
  let workInner = rIn + Math.min(0.4, totalWidth * 0.04);

  let strobeRim: [number, number] | null = null;
  if (includeOuterStrobeRim && totalWidth >= 14.0) {
    const rimWidth = Math.min(3.0, Math.max(2.0, totalWidth * 0.062));
    const lo = workOuter - rimWidth;
    strobeRim = [lo, workOuter];
    workOuter = lo - 0.8;
  }

  let hubBadge: [number, number] | null = null;
  if (includeHubBadge && workOuter - workInner >= 14.0) {
    const hubWidth = Math.min(6.2, Math.max(4.2, totalWidth * 0.13));
    const hi = workInner + hubWidth;
    hubBadge = [workInner, hi];
    workInner = hi + 0.8;
  }

  const remaining = Math.max(2.0, workOuter - workInner);
  let middleTrack: [number, number] | null = null;
  let outerTrack: [number, number];
  if (includeMiddleRing && remaining >= 19.0) {
    const gap = 1.0;
    const midWidth = (remaining - gap) * 0.35;
    const midHi = workInner + midWidth;
    middleTrack = [workInner, midHi];
    outerTrack = [midHi + gap, workOuter];
  } else {
    outerTrack = [workInner, workOuter];
  }

  return { strobeRim, outerTrack, middleTrack, hubBadge };
}

function syncStrobeHz(rpm: number, frameCount: number): number {
  return Math.max(1, frameCount) * (Math.max(0, rpm) / 60.0);
}

function angularDriftDegPerStep(rpm: number, frameCount: number, fps: number): number {
  const n = Math.max(1, frameCount);
  const safeFps = Math.max(1e-6, fps);
  const stepAngleDeg = (6.0 * Math.max(0, rpm)) / safeFps;
  const slotDeg = 360.0 / n;
  const nearestWhole = Math.round(stepAngleDeg / slotDeg);
  const drift = stepAngleDeg - nearestWhole * slotDeg;
  return Math.abs(drift) < 1e-9 ? 0.0 : drift;
}

function recommendedShutterDenominator(rpm: number, frameCount: number): number {
  const maxExp = 1.0 / Math.max(1.0, 8.0 * syncStrobeHz(rpm, frameCount));
  const minDenom = Math.ceil(1.0 / Math.max(1e-9, maxExp));
  const standard = STANDARD_SHUTTERS.find((d) => d >= minDenom);
  if (standard !== undefined) return standard;
  return Math.max(60, Math.ceil(minDenom / 1000) * 1000);
}

function frameAngleRadians(index: number, frameCount: number, dir: ZoetropeSpinDirection): number {
  const step = (2 * Math.PI) / Math.max(1, frameCount);
  return dir === "cw" ? (index === 0 ? 0 : -index * step) : index * step;
}

function discRotationRadians(seconds: number, rpm: number, dir: ZoetropeSpinDirection): number {
  const delta = 2 * Math.PI * (Math.max(0, rpm) / 60.0) * seconds;
  return dir === "cw" ? delta : -delta;
}

function activeFrameAtGate(seconds: number, rpm: number, frameCount: number, dir: ZoetropeSpinDirection): number {
  const n = Math.max(1, frameCount);
  const rot = discRotationRadians(seconds, rpm, dir);
  const step = (2 * Math.PI) / n;
  const rawIdx = Math.round(dir === "cw" ? rot / step : -rot / step);
  return ((rawIdx % n) + n) % n;
}

function drawCurvedRingText(
  ctx: CanvasRenderingContext2D,
  text: string,
  cx: number,
  cy: number,
  radiusPx: number,
  centerAngleRad: number,
  bottomArc: boolean,
  fontPx: number,
  color: string,
): void {
  const cleaned = text.trim();
  if (!cleaned) return;
  ctx.save();
  ctx.font = `600 ${fontPx}px "Inter", "Segoe UI", sans-serif`;
  ctx.fillStyle = color;
  ctx.textAlign = "center";
  ctx.textBaseline = "middle";

  const chars = Array.from(cleaned);
  const tracking = fontPx * 0.14;
  const widths = chars.map((ch) => ctx.measureText(ch).width + tracking);
  const totalWidth = widths.reduce((a, b) => a + b, 0) - tracking;
  let cursor = -totalWidth * 0.5;

  for (let i = 0; i < chars.length; i++) {
    const cw = widths[i] - tracking;
    const charMid = cursor + cw * 0.5;
    cursor += widths[i];
    const dTheta = charMid / Math.max(8, radiusPx);
    const theta = bottomArc ? centerAngleRad - dTheta : centerAngleRad + dTheta;
    const x = cx + radiusPx * Math.cos(theta);
    const y = cy + radiusPx * Math.sin(theta);
    ctx.save();
    ctx.translate(x, y);
    ctx.rotate(bottomArc ? theta - Math.PI * 0.5 : theta + Math.PI * 0.5);
    ctx.fillText(chars[i], 0, 0);
    ctx.restore();
  }
  ctx.restore();
}

function drawWireframeShapeFrame(
  ctx: CanvasRenderingContext2D,
  shapeId: ExtendedShapeId,
  halfExtent: number,
  yawRad: number,
  pitchRad: number,
  primary: string,
  secondary: string,
): void {
  const mesh = buildExtendedShapeMesh(shapeId);
  const pos = mesh.positions;
  const idx = mesh.indices;
  const cy = Math.cos(yawRad);
  const sy = Math.sin(yawRad);
  const cp = Math.cos(pitchRad);
  const sp = Math.sin(pitchRad);

  const tris: Array<{
    ax: number;
    ay: number;
    bx: number;
    by: number;
    cx: number;
    cy: number;
    zAvg: number;
    shade: number;
  }> = [];

  const xform = (vIdx: number): [number, number, number] => {
    const x0 = pos[vIdx * 3];
    const y0 = pos[vIdx * 3 + 1];
    const z0 = pos[vIdx * 3 + 2];
    const x1 = x0 * cy + z0 * sy;
    const z1 = -x0 * sy + z0 * cy;
    const y2 = y0 * cp - z1 * sp;
    const z2 = y0 * sp + z1 * cp;
    return [x1, y2, z2];
  };

  for (let t = 0; t + 2 < idx.length; t += 3) {
    const a = xform(idx[t]);
    const b = xform(idx[t + 1]);
    const c = xform(idx[t + 2]);
    const e1x = b[0] - a[0];
    const e1y = b[1] - a[1];
    const e1z = b[2] - a[2];
    const e2x = c[0] - a[0];
    const e2y = c[1] - a[1];
    const e2z = c[2] - a[2];
    let nx = e1y * e2z - e1z * e2y;
    let ny = e1z * e2x - e1x * e2z;
    let nz = e1x * e2y - e1y * e2x;
    const nl = Math.hypot(nx, ny, nz);
    if (nl < 1e-6) continue;
    nx /= nl;
    ny /= nl;
    nz /= nl;
    if (nz < 0) continue; // back-face cull
    const diff = Math.max(0, nx * 0.45 + ny * 0.55 + nz * 0.7);
    tris.push({
      ax: a[0] * halfExtent,
      ay: -a[1] * halfExtent,
      bx: b[0] * halfExtent,
      by: -b[1] * halfExtent,
      cx: c[0] * halfExtent,
      cy: -c[1] * halfExtent,
      zAvg: (a[2] + b[2] + c[2]) / 3,
      shade: 0.28 + 0.72 * diff,
    });
  }

  tris.sort((u, v) => u.zAvg - v.zAvg);
  for (const tri of tris) {
    ctx.beginPath();
    ctx.moveTo(tri.ax, tri.ay);
    ctx.lineTo(tri.bx, tri.by);
    ctx.lineTo(tri.cx, tri.cy);
    ctx.closePath();
    ctx.globalAlpha = Math.min(1, tri.shade);
    ctx.fillStyle = tri.shade > 0.7 ? primary : secondary;
    ctx.fill();
    ctx.globalAlpha = 0.35;
    ctx.strokeStyle = primary;
    ctx.lineWidth = Math.max(0.5, halfExtent * 0.035);
    ctx.stroke();
  }
  ctx.globalAlpha = 1;
}

/** Render the full 120 mm circular zoetrope decal onto any square 2D canvas. */
function renderZoetropeDiscCanvas(
  canvas: HTMLCanvasElement,
  sizePx: number,
  cfg: DecalRenderConfig,
  importedFrames: readonly ImportedFrameBitmap[],
  activeDoc?: StudioDocument,
): void {
  canvas.width = sizePx;
  canvas.height = sizePx;
  const ctx = canvas.getContext("2d");
  if (!ctx) return;

  const pal = PALETTES[cfg.palette];
  const cx = sizePx * 0.5;
  const cy = sizePx * 0.5;
  const pxPerMm = sizePx / DISC_OUTER_DIAMETER_MM;
  const mm = (val: number) => val * pxPerMm;

  const bands = computeTrackBands(
    cfg.stock,
    cfg.includeOuterStrobeRim,
    cfg.includeMiddleRing,
    cfg.includeHubBadge,
  );

  ctx.clearRect(0, 0, sizePx, sizePx);

  // Outer polycarbonate disc silhouette (subtle guide outside printable annulus)
  if (cfg.showDiscSilhouette) {
    ctx.save();
    ctx.beginPath();
    ctx.arc(cx, cy, mm(DISC_OUTER_RADIUS_MM), 0, Math.PI * 2);
    ctx.arc(cx, cy, mm(SPINDLE_HOLE_RADIUS_MM), 0, Math.PI * 2, true);
    ctx.fillStyle = pal.lightBg ? "#e4e4e7" : "#18181d";
    ctx.fill("evenodd");
    ctx.restore();
  }

  // Ink printable annulus (with optional 1.0 mm diameter bleed = 0.5 mm radial)
  const inkOuterR = Math.min(
    DISC_OUTER_RADIUS_MM,
    cfg.stock.outerRadiusMm + (cfg.includeBleed ? 0.5 : 0),
  );
  const inkInnerR = Math.max(
    6.0,
    cfg.stock.innerRadiusMm - (cfg.includeBleed ? 0.5 : 0),
  );

  ctx.save();
  ctx.beginPath();
  ctx.arc(cx, cy, mm(inkOuterR), 0, Math.PI * 2);
  ctx.arc(cx, cy, mm(inkInnerR), 0, Math.PI * 2, true);
  ctx.clip("evenodd");

  ctx.fillStyle = pal.bg;
  ctx.fillRect(0, 0, sizePx, sizePx);

  // Subtle concentric ring ground separation
  ctx.beginPath();
  ctx.arc(cx, cy, mm(bands.outerTrack[1]), 0, Math.PI * 2);
  ctx.arc(cx, cy, mm(bands.outerTrack[0]), 0, Math.PI * 2, true);
  ctx.fillStyle = pal.ringBg;
  ctx.fill("evenodd");

  const n = cfg.frameCount;
  const stepAngle = (2 * Math.PI) / n;

  // Outer strobe timing ticks
  if (bands.strobeRim) {
    const [r0, r1] = bands.strobeRim;
    const tickCount = n * 2;
    for (let i = 0; i < tickCount; i++) {
      const a0 = -Math.PI * 0.5 + (i / tickCount) * Math.PI * 2;
      const a1 = a0 + (Math.PI * 2) / tickCount * 0.48;
      ctx.beginPath();
      ctx.arc(cx, cy, mm(r1), a0, a1);
      ctx.arc(cx, cy, mm(r0), a1, a0, true);
      ctx.closePath();
      ctx.fillStyle = i % 2 === 0 ? pal.primary : pal.accent;
      ctx.globalAlpha = i % 2 === 0 ? 0.92 : 0.35;
      ctx.fill();
    }
    ctx.globalAlpha = 1;
  }

  // Outer primary zoetrope frame track
  const [outR0, outR1] = bands.outerTrack;
  const outMidR = 0.5 * (outR0 + outR1);
  const outHalfH = 0.44 * (outR1 - outR0);
  const arcHalfW = 0.42 * outMidR * stepAngle;
  const cellHalfMm = Math.min(outHalfH, arcHalfW);

  for (let f = 0; f < n; f++) {
    const phase = f / n;
    // Bearing clockwise from 12 o'clock (-pi/2 in canvas coords)
    const bearing = frameAngleRadians(f, n, cfg.spinDirection);
    const theta = -Math.PI * 0.5 + bearing;
    const fx = cx + mm(outMidR) * Math.cos(theta);
    const fy = cy + mm(outMidR) * Math.sin(theta);

    ctx.save();
    ctx.translate(fx, fy);
    ctx.rotate(theta + Math.PI * 0.5);

    const rCell = mm(cellHalfMm);
    const hueColor =
      cfg.palette === "holographicPrism"
        ? `hsl(${Math.round(phase * 360)}, 88%, 64%)`
        : pal.primary;

    if (cfg.sourceKind === "importedStrip" && importedFrames.length > 0) {
      const srcIdx = Math.min(
        importedFrames.length - 1,
        Math.floor((f * importedFrames.length) / n),
      );
      const bmp = importedFrames[srcIdx].image;
      const side = rCell * 1.92;
      ctx.drawImage(bmp, -side * 0.5, -side * 0.5, side, side);
    } else if (cfg.sourceKind === "activeProject" && activeDoc && activeDoc.layers.length > 0) {
      const firstModel = activeDoc.layers.find((l) => l.isVisible && l.kind === "model3D");
      const shapeId: ExtendedShapeId = firstModel?.modelId ?? cfg.sculptedShape;
      drawWireframeShapeFrame(
        ctx,
        shapeId,
        rCell * 0.92,
        phase * Math.PI * 2,
        0.35 + 0.18 * Math.sin(phase * Math.PI * 2),
        hueColor,
        pal.secondary,
      );
    } else if (cfg.artPreset === "sculpted3DSpin") {
      drawWireframeShapeFrame(
        ctx,
        cfg.sculptedShape,
        rCell * 0.92,
        phase * Math.PI * 2,
        0.32 + 0.2 * Math.sin(phase * Math.PI * 2),
        hueColor,
        pal.secondary,
      );
    } else if (cfg.artPreset === "cosmicOrbit") {
      // Orbiting crescent + pulsing twin satellites
      const pulse = 0.72 + 0.28 * Math.sin(phase * Math.PI * 2);
      ctx.strokeStyle = pal.accent;
      ctx.lineWidth = Math.max(1, rCell * 0.08);
      ctx.beginPath();
      ctx.ellipse(0, 0, rCell * 0.92, rCell * 0.42, phase * Math.PI * 2, 0, Math.PI * 2);
      ctx.stroke();

      ctx.fillStyle = hueColor;
      ctx.beginPath();
      ctx.arc(0, 0, rCell * 0.42 * pulse, 0, Math.PI * 2);
      ctx.fill();

      const satA = phase * Math.PI * 2;
      ctx.fillStyle = pal.secondary;
      ctx.beginPath();
      ctx.arc(Math.cos(satA) * rCell * 0.8, Math.sin(satA) * rCell * 0.4, rCell * 0.18, 0, Math.PI * 2);
      ctx.fill();
    } else if (cfg.artPreset === "sacredMandala") {
      const petals = 6;
      const bloom = 0.55 + 0.45 * Math.sin(phase * Math.PI * 2);
      ctx.rotate(phase * Math.PI * 2 * 0.5);
      for (let p = 0; p < petals; p++) {
        const pa = (p / petals) * Math.PI * 2;
        ctx.save();
        ctx.rotate(pa);
        ctx.beginPath();
        ctx.moveTo(0, 0);
        ctx.quadraticCurveTo(rCell * 0.45 * bloom, -rCell * 0.45, 0, -rCell * 0.95);
        ctx.quadraticCurveTo(-rCell * 0.45 * bloom, -rCell * 0.45, 0, 0);
        ctx.fillStyle = p % 2 === 0 ? hueColor : pal.secondary;
        ctx.globalAlpha = 0.88;
        ctx.fill();
        ctx.restore();
      }
      ctx.globalAlpha = 1;
    } else {
      // Wave Pulse equalizer bars
      const bars = 5;
      const bw = (rCell * 1.55) / bars;
      for (let b = 0; b < bars; b++) {
        const h =
          rCell * (0.35 + 0.65 * Math.abs(Math.sin(phase * Math.PI * 2 + b * 0.72)));
        ctx.fillStyle = b % 2 === 0 ? hueColor : pal.secondary;
        ctx.fillRect(-rCell * 0.78 + b * bw + bw * 0.14, -h * 0.5, bw * 0.72, h);
      }
    }

    if (cfg.showFrameNumbers) {
      ctx.font = `600 ${Math.max(8, mm(1.65))}px ui-monospace, SFMono-Regular, monospace`;
      ctx.fillStyle = pal.ink;
      ctx.globalAlpha = 0.7;
      ctx.textAlign = "center";
      ctx.textBaseline = "middle";
      ctx.fillText(String(f + 1).padStart(2, "0"), 0, -mm(outHalfH) + mm(1.2));
      ctx.globalAlpha = 1;
    }

    ctx.restore();
  }

  // Middle counter-rotating geometric track
  if (bands.middleTrack) {
    const [m0, m1] = bands.middleTrack;
    const midR = 0.5 * (m0 + m1);
    const midHalf = 0.36 * (m1 - m0);
    const midCount = n + (cfg.spinDirection === "cw" ? 1 : -1);
    for (let i = 0; i < midCount; i++) {
      const theta = -Math.PI * 0.5 + (i / midCount) * Math.PI * 2;
      const x = cx + mm(midR) * Math.cos(theta);
      const y = cy + mm(midR) * Math.sin(theta);
      ctx.save();
      ctx.translate(x, y);
      ctx.rotate(theta + Math.PI * 0.5 + (i / midCount) * Math.PI);
      const s = mm(midHalf);
      ctx.beginPath();
      ctx.moveTo(0, -s);
      ctx.lineTo(s * 0.62, 0);
      ctx.lineTo(0, s);
      ctx.lineTo(-s * 0.62, 0);
      ctx.closePath();
      ctx.fillStyle = i % 2 === 0 ? pal.secondary : pal.accent;
      ctx.globalAlpha = 0.85;
      ctx.fill();
      ctx.restore();
    }
    ctx.globalAlpha = 1;
  }

  // Hub specs ring with curved Title (top) and Subtitle (bottom)
  if (bands.hubBadge) {
    const [h0, h1] = bands.hubBadge;
    const hMid = 0.5 * (h0 + h1);
    ctx.strokeStyle = pal.guide;
    ctx.lineWidth = Math.max(1, mm(0.22));
    ctx.beginPath();
    ctx.arc(cx, cy, mm(h1), 0, Math.PI * 2);
    ctx.stroke();

    const fontPx = Math.max(9, mm(Math.min(2.6, (h1 - h0) * 0.52)));
    drawCurvedRingText(ctx, cfg.title || "HOLODISC", cx, cy, mm(hMid), -Math.PI * 0.5, false, fontPx, pal.ink);
    const bottomText =
      cfg.subtitle.trim() ||
      `${Math.round(cfg.rpm)} RPM · ${cfg.frameCount}F · ${Math.round(cfg.targetFps)} FPS`;
    drawCurvedRingText(ctx, bottomText, cx, cy, mm(hMid), Math.PI * 0.5, true, fontPx * 0.84, pal.primary);
  }

  ctx.restore(); // end ink clip

  // Center spindle hole cutout (15 mm)
  ctx.save();
  ctx.beginPath();
  ctx.arc(cx, cy, mm(SPINDLE_HOLE_RADIUS_MM), 0, Math.PI * 2);
  ctx.fillStyle = "#050507";
  ctx.fill();
  ctx.restore();

  // Optional 1:1 Cut Guides & Crosshairs
  if (cfg.includeCutGuides) {
    ctx.save();
    ctx.setLineDash([mm(1.5), mm(1.2)]);
    ctx.lineWidth = Math.max(1, mm(0.24));

    // Printable outer boundary
    ctx.strokeStyle = pal.guide;
    ctx.beginPath();
    ctx.arc(cx, cy, mm(cfg.stock.outerRadiusMm), 0, Math.PI * 2);
    ctx.stroke();

    // Printable inner boundary
    ctx.beginPath();
    ctx.arc(cx, cy, mm(cfg.stock.innerRadiusMm), 0, Math.PI * 2);
    ctx.stroke();

    // 15 mm spindle cut guide
    ctx.strokeStyle = "#f87171";
    ctx.beginPath();
    ctx.arc(cx, cy, mm(SPINDLE_HOLE_RADIUS_MM), 0, Math.PI * 2);
    ctx.stroke();

    // Center registration crosshair
    ctx.setLineDash([]);
    ctx.strokeStyle = "rgba(255, 255, 255, 0.5)";
    ctx.lineWidth = Math.max(1, mm(0.2));
    const crossLen = mm(4.2);
    ctx.beginPath();
    ctx.moveTo(cx - crossLen, cy);
    ctx.lineTo(cx + crossLen, cy);
    ctx.moveTo(cx, cy - crossLen);
    ctx.lineTo(cx, cy + crossLen);
    ctx.stroke();

    // 12 o'clock index notch
    ctx.strokeStyle = pal.primary;
    ctx.lineWidth = Math.max(1.2, mm(0.35));
    ctx.beginPath();
    ctx.moveTo(cx, cy - mm(DISC_OUTER_RADIUS_MM));
    ctx.lineTo(cx, cy - mm(cfg.stock.outerRadiusMm - 1.5));
    ctx.stroke();
    ctx.restore();
  }
}

function buildOneToOneSvgString(cfg: DecalRenderConfig, discPngDataUrl: string): string {
  const rOut = cfg.stock.outerRadiusMm.toFixed(2);
  const rIn = cfg.stock.innerRadiusMm.toFixed(2);
  const guideStroke = PALETTES[cfg.palette].lightBg ? "#0ea5e9" : "#38bdf8";

  const cutGuidesMarkup = cfg.includeCutGuides
    ? `
    <g id="cut-guides" fill="none" stroke-width="0.25">
      <circle cx="60" cy="60" r="60" stroke="#94a3b8" stroke-dasharray="1.5 1.2" />
      <circle cx="60" cy="60" r="${rOut}" stroke="${guideStroke}" stroke-dasharray="1.5 1.2" />
      <circle cx="60" cy="60" r="${rIn}" stroke="${guideStroke}" stroke-dasharray="1.5 1.2" />
      <circle cx="60" cy="60" r="${SPINDLE_HOLE_RADIUS_MM.toFixed(2)}" stroke="#f87171" stroke-dasharray="1.2 1.0" />
      <line x1="55.5" y1="60" x2="64.5" y2="60" stroke="#94a3b8" stroke-width="0.2" />
      <line x1="60" y1="55.5" x2="60" y2="64.5" stroke="#94a3b8" stroke-width="0.2" />
    </g>`
    : "";

  return `<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="120mm" height="120mm" viewBox="0 0 120 120">
  <title>${escapeXml(cfg.title || "HoloDisc Zoetrope Decal")}</title>
  <defs>
    <mask id="spindle-cutout">
      <rect width="120" height="120" fill="white" />
      <circle cx="60" cy="60" r="${SPINDLE_HOLE_RADIUS_MM.toFixed(2)}" fill="black" />
    </mask>
  </defs>
  <image href="${discPngDataUrl}" x="0" y="0" width="120" height="120" mask="url(#spindle-cutout)" />
  ${cutGuidesMarkup}
</svg>`;
}

function buildPrintableSheetHtml(cfg: DecalRenderConfig, discPngDataUrl: string): string {
  const pageW = cfg.paperSize === "a4" ? "210mm" : "215.9mm";
  const pageH = cfg.paperSize === "a4" ? "297mm" : "279.4mm";
  const discs = cfg.sheetLayout === "twoUp" ? [0, 1] : [0];
  const caption = `${Math.round(cfg.rpm)} RPM · ${cfg.frameCount} frames · ${Math.round(cfg.targetFps)} fps · Shutter <= 1/${recommendedShutterDenominator(cfg.rpm, cfg.frameCount)} s · ${cfg.spinDirection.toUpperCase()} · ${cfg.stock.shortLabel}`;

  const discTags = discs
    .map(
      () => `
      <div class="disc-wrap">
        <img src="${discPngDataUrl}" class="disc-img" alt="120 mm Zoetrope Decal" />
      </div>`,
    )
    .join("\n");

  return `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <title>${escapeXml(cfg.title || "HoloDisc")} — 1:1 Zoetrope Print Sheet</title>
  <style>
    @page { size: ${pageW} ${pageH}; margin: 0; }
    * { box-sizing: border-box; }
    html, body {
      margin: 0;
      padding: 0;
      width: ${pageW};
      height: ${pageH};
      background: #ffffff;
      color: #111114;
      font-family: "Inter", "Segoe UI", -apple-system, sans-serif;
      display: flex;
      flex-direction: column;
      align-items: center;
      justify-content: center;
      gap: 4mm;
    }
    .disc-wrap {
      width: 120mm;
      height: 120mm;
      position: relative;
      display: flex;
      align-items: center;
      justify-content: center;
    }
    .disc-img {
      width: 120mm;
      height: 120mm;
      display: block;
    }
    .ruler-block {
      margin-top: 3mm;
      display: flex;
      flex-direction: column;
      align-items: center;
      gap: 1.5mm;
    }
    .ruler-bar {
      width: 50mm;
      height: 3.2mm;
      border-left: 0.35mm solid #111114;
      border-right: 0.35mm solid #111114;
      border-bottom: 0.35mm solid #111114;
      background: repeating-linear-gradient(
        90deg,
        transparent 0mm,
        transparent 9.75mm,
        #111114 9.75mm,
        #111114 10mm
      );
    }
    .caption {
      font-size: 8.5pt;
      color: #3f3f46;
      letter-spacing: 0.01em;
    }
    @media print {
      body { -webkit-print-color-adjust: exact; print-color-adjust: exact; }
    }
  </style>
</head>
<body>
  ${discTags}
  <div class="ruler-block">
    <div class="ruler-bar"></div>
    <div class="caption">50.0 mm Scale Check (Print at 100% / Actual Size) · ${escapeXml(caption)}</div>
  </div>
</body>
</html>`;
}

function escapeXml(str: string): string {
  return str
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&apos;");
}

function triggerDownload(blob: Blob, filename: string): void {
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  document.body.removeChild(a);
  setTimeout(() => URL.revokeObjectURL(url), 4000);
}

export function ZoetropeDecalModal({
  open,
  document: activeDoc,
  onClose,
  onStatusMessage,
}: ZoetropeDecalModalProps) {
  const [previewMode, setPreviewMode] = useState<ZoetropePreviewMode>("strobeLocked");
  const [isPlaying, setIsPlaying] = useState(true);
  const [showGuides, setShowGuides] = useState(true);

  const [sourceKind, setSourceKind] = useState<ZoetropeSourceKind>("preset");
  const [artPreset, setArtPreset] = useState<ZoetropeArtPreset>("sculpted3DSpin");
  const [sculptedShape, setSculptedShape] = useState<ExtendedShapeId>("crystal");
  const [palette, setPalette] = useState<ZoetropePaletteId>("obsidianGold");

  const [stockPreset, setStockPreset] = useState<ZoetropeStockPreset>("verbatim");
  const [customInnerMm, setCustomInnerMm] = useState(22.0);
  const [customOuterMm, setCustomOuterMm] = useState(118.0);

  const [frameCount, setFrameCount] = useState(12);
  const [rpm, setRpm] = useState(120);
  const [targetFps, setTargetFps] = useState<number>(30);
  const [spinDirection, setSpinDirection] = useState<ZoetropeSpinDirection>("cw");

  const [title, setTitle] = useState(() => activeDoc?.title?.trim() || "HOLODISC");
  const [subtitle, setSubtitle] = useState("OPTICAL ZOETROPE · 1:1");

  const [includeOuterStrobeRim, setIncludeOuterStrobeRim] = useState(true);
  const [includeMiddleRing, setIncludeMiddleRing] = useState(true);
  const [includeHubBadge, setIncludeHubBadge] = useState(true);
  const [includeCutGuides, setIncludeCutGuides] = useState(true);
  const [includeBleed, setIncludeBleed] = useState(false);
  const [paperSize, setPaperSize] = useState<ZoetropePaperSize>("usLetter");
  const [sheetLayout, setSheetLayout] = useState<ZoetropeSheetLayout>("oneUp");

  const [importedFrames, setImportedFrames] = useState<ImportedFrameBitmap[]>([]);
  const [importLabel, setImportLabel] = useState<string | null>(null);
  const [feedback, setFeedback] = useState<string | null>(null);
  const [liveGateFrame, setLiveGateFrame] = useState(0);

  const stageCanvasRef = useRef<HTMLCanvasElement | null>(null);
  const offscreenDiscRef = useRef<HTMLCanvasElement | null>(null);
  const fileInputRef = useRef<HTMLInputElement | null>(null);
  const elapsedRef = useRef(0);
  const lastFrameTsRef = useRef<number | null>(null);

  useEffect(() => {
    if (open && activeDoc?.title?.trim()) {
      setTitle(activeDoc.title.trim());
    }
  }, [open, activeDoc?.title]);

  const stock = useMemo(
    () => resolveStockGeometry(stockPreset, customInnerMm, customOuterMm),
    [stockPreset, customInnerMm, customOuterMm],
  );

  const bands = useMemo(
    () => computeTrackBands(stock, includeOuterStrobeRim, includeMiddleRing, includeHubBadge),
    [stock, includeOuterStrobeRim, includeMiddleRing, includeHubBadge],
  );

  const strobeHz = useMemo(() => syncStrobeHz(rpm, frameCount), [rpm, frameCount]);
  const driftDeg = useMemo(
    () => angularDriftDegPerStep(rpm, frameCount, targetFps),
    [rpm, frameCount, targetFps],
  );
  const slotsPerStep = useMemo(() => strobeHz / Math.max(1, targetFps), [strobeHz, targetFps]);
  const isLocked = Math.abs(driftDeg) < 0.05 && Math.round(slotsPerStep) === 1;
  const shutterDenom = useMemo(
    () => recommendedShutterDenominator(rpm, frameCount),
    [rpm, frameCount],
  );

  const warnings = useMemo<DecalWarning[]>(() => {
    const out: DecalWarning[] = [];
    if (Math.abs(driftDeg) > 0.25) {
      out.push({
        id: "drift",
        severity: "caution",
        message: `Unlocked strobe timing (drift ${driftDeg >= 0 ? "+" : ""}${driftDeg.toFixed(1)}°/step). Click Auto-Sync RPM for stationary motion.`,
      });
    }
    const nearestStride = Math.round(slotsPerStep);
    if (nearestStride === 0) {
      out.push({
        id: "slow-stride",
        severity: "info",
        message: `Strobe frequency (${strobeHz.toFixed(1)} Hz) is below 1:1 lock at ${targetFps} fps. Raise RPM or frame count.`,
      });
    } else if (nearestStride >= 2) {
      out.push({
        id: "multi-stride",
        severity: "info",
        message: `Disc advances ${nearestStride} slots per ${targetFps} fps snap (sub-harmonic playback).`,
      });
    }
    if (stock.radialWidthMm < 12.0) {
      out.push({
        id: "narrow-ring",
        severity: "caution",
        message: `Narrow printable band (${stock.radialWidthMm.toFixed(1)} mm). Frame detail will be small.`,
      });
    }

    // Frame-aspect ratio validation across the primary zoetrope ring
    const [r0, r1] = bands.outerTrack;
    const radialH = Math.max(1, r1 - r0);
    const midR = 0.5 * (r0 + r1);
    const sectorArcW = (2 * Math.PI * midR) / Math.max(1, frameCount);
    const aspectRatio = sectorArcW / radialH;
    if (aspectRatio < 0.48) {
      out.push({
        id: "aspect-cramped",
        severity: "caution",
        message: `Frame aspect ${aspectRatio.toFixed(2)}:1 is narrow (${sectorArcW.toFixed(1)}×${radialH.toFixed(1)} mm). Lower frame count or enable Middle Ring to widen cells.`,
      });
    } else if (aspectRatio > 2.35) {
      out.push({
        id: "aspect-wide",
        severity: "info",
        message: `Frame aspect ${aspectRatio.toFixed(2)}:1 is wide (${sectorArcW.toFixed(1)}×${radialH.toFixed(1)} mm). Increase frame count for smoother animation.`,
      });
    }

    if (shutterDenom >= 2000) {
      const rimSpeed = 2 * Math.PI * (stock.outerRadiusMm / 1000) * (rpm / 60);
      out.push({
        id: "fast-shutter",
        severity: "info",
        message: `High rim speed (${rimSpeed.toFixed(2)} m/s): use bright direct light and shutter <= 1/${shutterDenom} s.`,
      });
    }

    if (sourceKind === "importedStrip" && importedFrames.length === 0) {
      out.push({
        id: "missing-import",
        severity: "caution",
        message: "Import a horizontal frame strip or multiple PNG/JPG frames to populate the ring.",
      });
    }
    return out;
  }, [
    driftDeg,
    slotsPerStep,
    strobeHz,
    targetFps,
    stock.radialWidthMm,
    stock.outerRadiusMm,
    bands.outerTrack,
    frameCount,
    shutterDenom,
    rpm,
    sourceKind,
    importedFrames.length,
  ]);

  const renderConfig = useMemo<DecalRenderConfig>(
    () => ({
      title,
      subtitle,
      stock,
      spinDirection,
      rpm,
      targetFps,
      frameCount,
      sourceKind,
      artPreset,
      sculptedShape,
      palette,
      includeOuterStrobeRim,
      includeMiddleRing,
      includeHubBadge,
      includeCutGuides: includeCutGuides || previewMode === "cutGuides",
      includeBleed,
      showFrameNumbers: showGuides || previewMode === "cutGuides",
      showDiscSilhouette: true,
      paperSize,
      sheetLayout,
    }),
    [
      title,
      subtitle,
      stock,
      spinDirection,
      rpm,
      targetFps,
      frameCount,
      sourceKind,
      artPreset,
      sculptedShape,
      palette,
      includeOuterStrobeRim,
      includeMiddleRing,
      includeHubBadge,
      includeCutGuides,
      previewMode,
      includeBleed,
      showGuides,
      paperSize,
      sheetLayout,
    ],
  );

  // Re-render cached offscreen disc texture whenever design parameters change
  useEffect(() => {
    if (!open) return;
    if (!offscreenDiscRef.current) {
      offscreenDiscRef.current = document.createElement("canvas");
    }
    renderZoetropeDiscCanvas(offscreenDiscRef.current, 768, renderConfig, importedFrames, activeDoc);
  }, [open, renderConfig, importedFrames, activeDoc]);

  // Live animation loop for Strobe-Locked, Raw Spin, and Cut Guides preview
  useEffect(() => {
    if (!open) return;
    let rafId = 0;

    const drawFrame = (nowMs: number) => {
      const canvas = stageCanvasRef.current;
      const discSource = offscreenDiscRef.current;
      if (canvas && discSource) {
        if (isPlaying && previewMode !== "cutGuides") {
          if (lastFrameTsRef.current !== null) {
            elapsedRef.current += Math.max(0, (nowMs - lastFrameTsRef.current) / 1000);
          }
          lastFrameTsRef.current = nowMs;
        } else {
          lastFrameTsRef.current = null;
        }

        const sampleTime =
          previewMode === "cutGuides"
            ? 0
            : previewMode === "rawSpin"
              ? elapsedRef.current
              : Math.floor(elapsedRef.current * targetFps) / Math.max(1, targetFps);

        const angleRad =
          previewMode === "cutGuides"
            ? 0
            : discRotationRadians(sampleTime, rpm, spinDirection);

        const gateIdx = activeFrameAtGate(sampleTime, rpm, frameCount, spinDirection);
        setLiveGateFrame((prev) => (prev === gateIdx ? prev : gateIdx));

        const dpr = Math.min(2, window.devicePixelRatio || 1);
        const cssSize = 356;
        const pxSize = Math.round(cssSize * dpr);
        if (canvas.width !== pxSize || canvas.height !== pxSize) {
          canvas.width = pxSize;
          canvas.height = pxSize;
        }
        const ctx = canvas.getContext("2d");
        if (ctx) {
          ctx.save();
          ctx.scale(dpr, dpr);
          ctx.clearRect(0, 0, cssSize, cssSize);

          const cx = cssSize * 0.5;
          const cy = cssSize * 0.5;
          const discDiameter = cssSize * 0.88;
          const discRadius = discDiameter * 0.5;

          // Soft platter shadow
          ctx.save();
          ctx.beginPath();
          ctx.arc(cx, cy + 4, discRadius, 0, Math.PI * 2);
          ctx.fillStyle = "rgba(0, 0, 0, 0.55)";
          ctx.shadowColor = "rgba(0, 0, 0, 0.72)";
          ctx.shadowBlur = 20;
          ctx.fill();
          ctx.restore();

          // Rotated disc image
          ctx.save();
          ctx.translate(cx, cy);
          ctx.rotate(angleRad);
          ctx.drawImage(discSource, -discRadius, -discRadius, discDiameter, discDiameter);
          ctx.restore();

          // Stationary 12 o'clock viewing gate wedge overlay
          if (showGuides || previewMode === "cutGuides") {
            const sectorRad = Math.min(0.62, Math.max(0.18, (2 * Math.PI) / frameCount));
            const rInFrac = bands.outerTrack[0] / DISC_OUTER_RADIUS_MM;
            const rOutFrac = bands.outerTrack[1] / DISC_OUTER_RADIUS_MM;
            const startA = -Math.PI * 0.5 - sectorRad * 0.5;
            const endA = -Math.PI * 0.5 + sectorRad * 0.5;

            ctx.save();
            ctx.beginPath();
            ctx.arc(cx, cy, discRadius * rOutFrac, startA, endA);
            ctx.arc(cx, cy, discRadius * rInFrac, endA, startA, true);
            ctx.closePath();
            ctx.strokeStyle = "rgba(56, 189, 248, 0.85)";
            ctx.lineWidth = 1.5;
            ctx.setLineDash([4, 3]);
            ctx.stroke();
            ctx.restore();
          }

          ctx.restore();
        }
      }
      rafId = requestAnimationFrame(drawFrame);
    };

    rafId = requestAnimationFrame(drawFrame);
    return () => {
      cancelAnimationFrame(rafId);
      lastFrameTsRef.current = null;
    };
  }, [open, isPlaying, previewMode, rpm, targetFps, spinDirection, frameCount, showGuides, bands.outerTrack]);

  const handleImportFiles = useCallback(
    async (e: ChangeEvent<HTMLInputElement>) => {
      const files = Array.from(e.target.files ?? []);
      e.target.value = "";
      if (files.length === 0) return;

      try {
        const loadImg = (file: File): Promise<HTMLImageElement> =>
          new Promise((resolve, reject) => {
            const url = URL.createObjectURL(file);
            const img = new Image();
            img.onload = () => {
              URL.revokeObjectURL(url);
              resolve(img);
            };
            img.onerror = () => {
              URL.revokeObjectURL(url);
              reject(new Error(`Could not load ${file.name}`));
            };
            img.src = url;
          });

        const frames: ImportedFrameBitmap[] = [];
        if (files.length === 1) {
          const img = await loadImg(files[0]);
          // Detect horizontal sprite strip (aspect >= 2.2) and auto-slice into frame slices
          const approxSlices = Math.round(img.naturalWidth / Math.max(1, img.naturalHeight));
          if (approxSlices >= 2 && approxSlices <= 32) {
            const sw = img.naturalWidth / approxSlices;
            const sh = img.naturalHeight;
            for (let i = 0; i < approxSlices; i++) {
              const slice = document.createElement("canvas");
              slice.width = Math.max(16, Math.round(sw));
              slice.height = Math.max(16, Math.round(sh));
              const sctx = slice.getContext("2d");
              if (sctx) sctx.drawImage(img, i * sw, 0, sw, sh, 0, 0, slice.width, slice.height);
              frames.push({ id: `slice-${i}`, name: `${files[0].name} #${i + 1}`, image: slice });
            }
          } else {
            frames.push({ id: `img-0`, name: files[0].name, image: img });
          }
          setImportLabel(`${files[0].name} (${frames.length} frames)`);
        } else {
          const sorted = [...files].sort((a, b) =>
            a.name.localeCompare(b.name, undefined, { numeric: true, sensitivity: "base" }),
          );
          for (let i = 0; i < sorted.length; i++) {
            const img = await loadImg(sorted[i]);
            frames.push({ id: `seq-${i}`, name: sorted[i].name, image: img });
          }
          setImportLabel(`${frames.length} image frames`);
        }

        setImportedFrames(frames);
        setSourceKind("importedStrip");
        setFeedback(`Imported ${frames.length} frame${frames.length === 1 ? "" : "s"}`);
      } catch (err) {
        setFeedback(err instanceof Error ? err.message : "Failed to import frame strip.");
      }
    },
    [],
  );

  const suggestedSlug = useMemo(() => {
    const slug = (title || "holodisc")
      .toLowerCase()
      .replace(/[^a-z0-9]+/g, "-")
      .replace(/^-|-$/g, "");
    return `${slug || "holodisc"}-zoetrope-${Math.round(rpm)}rpm-${frameCount}f`;
  }, [title, rpm, frameCount]);

  const renderExportDiscCanvas = useCallback(
    (sizePx: number): HTMLCanvasElement => {
      const c = document.createElement("canvas");
      renderZoetropeDiscCanvas(
        c,
        sizePx,
        {
          ...renderConfig,
          showFrameNumbers: false,
          showDiscSilhouette: false,
        },
        importedFrames,
        activeDoc,
      );
      return c;
    },
    [renderConfig, importedFrames, activeDoc],
  );

  const handleExportPng600 = useCallback(() => {
    const c = renderExportDiscCanvas(DIRECT_DISC_600_DPI_PX);
    c.toBlob((blob) => {
      if (!blob) return;
      const filename = `${suggestedSlug}-600dpi.png`;
      triggerDownload(blob, filename);
      const msg = `Exported 600 DPI PNG (${DIRECT_DISC_600_DPI_PX}×${DIRECT_DISC_600_DPI_PX} px)`;
      setFeedback(msg);
      onStatusMessage?.(msg);
    }, "image/png");
  }, [renderExportDiscCanvas, suggestedSlug, onStatusMessage]);

  const handleExportSvg = useCallback(() => {
    const c = renderExportDiscCanvas(1600);
    const pngUrl = c.toDataURL("image/png");
    const svg = buildOneToOneSvgString(renderConfig, pngUrl);
    const filename = `${suggestedSlug}-1to1.svg`;
    triggerDownload(new Blob([svg], { type: "image/svg+xml;charset=utf-8" }), filename);
    const msg = `Exported 1:1 SVG (120×120 mm): ${filename}`;
    setFeedback(msg);
    onStatusMessage?.(msg);
  }, [renderExportDiscCanvas, renderConfig, suggestedSlug, onStatusMessage]);

  const handleExportPrintableHtml = useCallback(() => {
    const c = renderExportDiscCanvas(1800);
    const pngUrl = c.toDataURL("image/png");
    const html = buildPrintableSheetHtml(renderConfig, pngUrl);
    const filename = `${suggestedSlug}-print-1to1.html`;
    triggerDownload(new Blob([html], { type: "text/html;charset=utf-8" }), filename);
    const msg = `Exported 1:1 Printable PDF/HTML sheet (${paperSize === "a4" ? "A4" : "US Letter"})`;
    setFeedback(msg);
    onStatusMessage?.(msg);
  }, [renderExportDiscCanvas, renderConfig, suggestedSlug, paperSize, onStatusMessage]);

  const handlePrint1To1 = useCallback(() => {
    const c = renderExportDiscCanvas(1800);
    const pngUrl = c.toDataURL("image/png");
    const html = buildPrintableSheetHtml(renderConfig, pngUrl);

    const iframe = document.createElement("iframe");
    iframe.style.position = "fixed";
    iframe.style.right = "0";
    iframe.style.bottom = "0";
    iframe.style.width = "0";
    iframe.style.height = "0";
    iframe.style.border = "0";
    document.body.appendChild(iframe);

    const cleanup = () => {
      setTimeout(() => {
        if (iframe.parentNode) iframe.parentNode.removeChild(iframe);
      }, 1000);
    };

    const doc = iframe.contentWindow?.document;
    if (doc && iframe.contentWindow) {
      doc.open();
      doc.write(html);
      doc.close();
      iframe.onload = () => {
        iframe.contentWindow?.focus();
        iframe.contentWindow?.print();
        cleanup();
      };
      // Trigger print promptly for inline data URLs
      setTimeout(() => {
        try {
          iframe.contentWindow?.focus();
          iframe.contentWindow?.print();
        } catch {
          window.print();
        }
        cleanup();
      }, 120);
    } else {
      cleanup();
      window.print();
    }

    const msg = `Opened 1:1 Print dialog (120 mm exact scale · ${paperSize === "a4" ? "A4" : "US Letter"})`;
    setFeedback(msg);
    onStatusMessage?.(msg);
  }, [renderExportDiscCanvas, renderConfig, paperSize, onStatusMessage]);

  const handleAutoSyncRpm = () => {
    const exactRpm = (targetFps * 60) / Math.max(1, frameCount);
    setRpm(Math.min(600, Math.max(20, Math.round(exactRpm * 100) / 100)));
  };

  if (!open) return null;

  return (
    <div
      role="dialog"
      aria-modal="true"
      aria-label="Zoetrope Spindle Decal Studio"
      onMouseDown={(e) => {
        if (e.target === e.currentTarget) onClose();
      }}
      className="modal-scrim-frosted"
      style={{
        position: "fixed",
        inset: 0,
        zIndex: 80,
        display: "flex",
        alignItems: "center",
        justifyContent: "center",
        padding: 16,
      }}
    >
      <div
        style={{
          width: "min(840px, 96vw)",
          height: "min(590px, 92vh)",
          borderRadius: 14,
          background: "var(--panel, #1b1b1e)",
          border: "1px solid var(--border-strong, rgba(255,255,255,0.14))",
          boxShadow: "0 24px 64px rgba(0, 0, 0, 0.65)",
          color: "var(--text, #f2f2f5)",
          display: "flex",
          flexDirection: "column",
          overflow: "hidden",
        }}
      >
        {/* Header Bar */}
        <div
          style={{
            display: "flex",
            alignItems: "center",
            justifyContent: "space-between",
            padding: "11px 16px",
            borderBottom: "1px solid var(--border, rgba(255,255,255,0.08))",
            flexShrink: 0,
          }}
        >
          <div style={{ display: "flex", alignItems: "center", gap: 11 }}>
            <div
              style={{
                width: 34,
                height: 34,
                borderRadius: 9,
                background: "rgba(56, 189, 248, 0.14)",
                color: "var(--accent, #38bdf8)",
                display: "flex",
                alignItems: "center",
                justifyContent: "center",
              }}
            >
              <IconDisc size={18} />
            </div>
            <div>
              <div style={{ fontSize: 15.5, fontWeight: 600 }}>Zoetrope Decal</div>
              <div
                style={{
                  fontSize: 11.5,
                  color: "var(--muted, #9898a2)",
                  fontVariantNumeric: "tabular-nums",
                }}
              >
                {Math.round(rpm)} RPM · {frameCount} frames · {targetFps} fps · {strobeHz.toFixed(1)} Hz strobe
              </div>
            </div>
          </div>

          <div style={{ display: "flex", alignItems: "center", gap: 10 }}>
            <span
              className={isLocked ? "zoe-lock-ok" : "zoe-lock-warn"}
              style={{
                padding: "4px 10px",
                borderRadius: 999,
                fontSize: 11.5,
                fontWeight: 600,
                fontVariantNumeric: "tabular-nums",
                background: isLocked ? "rgba(52, 211, 153, 0.16)" : "rgba(251, 191, 36, 0.16)",
                border: `1px solid ${
                  isLocked ? "rgba(52, 211, 153, 0.35)" : "rgba(251, 191, 36, 0.35)"
                }`,
              }}
            >
              {isLocked
                ? `Locked · ${strobeHz.toFixed(0)} Hz`
                : `Drift ${driftDeg >= 0 ? "+" : ""}${driftDeg.toFixed(1)}°`}
            </span>
            <button
              type="button"
              onClick={onClose}
              aria-label="Close Zoetrope Decal Studio"
              style={iconSquareBtnStyle}
            >
              <IconClose size={14} />
            </button>
          </div>
        </div>

        {/* Split Body: Preview Stage (Left) + Controls Panel (Right 344px) */}
        <div style={{ flex: 1, minHeight: 0, display: "flex" }}>
          {/* Left Preview Stage */}
          <div
            style={{
              flex: 1,
              minWidth: 0,
              background: "var(--bg, #050507)",
              display: "flex",
              flexDirection: "column",
              alignItems: "center",
              justifyContent: "space-between",
              padding: "12px 16px",
              gap: 8,
            }}
          >
            {/* 3 Preview Modes */}
            <div
              role="tablist"
              aria-label="Preview Mode"
              style={{
                display: "inline-flex",
                padding: 3,
                borderRadius: 9,
                background: "var(--seg-track, #121215)",
                border: "1px solid var(--border, rgba(255,255,255,0.08))",
                gap: 2,
              }}
            >
              {(
                [
                  ["strobeLocked", "Strobe-Locked"],
                  ["rawSpin", "Raw Spin"],
                  ["cutGuides", "Cut Guides"],
                ] as const
              ).map(([mode, label]) => {
                const active = previewMode === mode;
                return (
                  <button
                    key={mode}
                    type="button"
                    role="tab"
                    aria-selected={active}
                    onClick={() => setPreviewMode(mode)}
                    style={{
                      height: 26,
                      padding: "0 12px",
                      borderRadius: 6,
                      border: "none",
                      background: active ? "var(--seg-active, #3a3a41)" : "transparent",
                      color: active ? "var(--text, #f2f2f5)" : "var(--muted, #9898a2)",
                      fontSize: 12,
                      fontWeight: active ? 600 : 500,
                      cursor: "pointer",
                    }}
                  >
                    {label}
                  </button>
                );
              })}
            </div>

            {/* Live Canvas & 12h Gate Readout */}
            <div
              style={{
                position: "relative",
                flex: 1,
                width: "100%",
                display: "flex",
                alignItems: "center",
                justifyContent: "center",
                minHeight: 0,
              }}
            >
              <canvas
                ref={stageCanvasRef}
                style={{ width: 356, height: 356, maxWidth: "100%", maxHeight: "100%" }}
              />
              {(showGuides || previewMode === "cutGuides") && (
                <div
                  style={{
                    position: "absolute",
                    top: 2,
                    left: "50%",
                    transform: "translateX(-50%)",
                    padding: "3px 10px",
                    borderRadius: 999,
                    // Dark glass on the always-dark preview stage: pin light text so it never
                    // inherits the light theme's dark var(--text).
                    background: "rgba(0, 0, 0, 0.72)",
                    border: "1px solid rgba(56, 189, 248, 0.45)",
                    color: "#f2f2f5",
                    fontSize: 10.5,
                    fontWeight: 500,
                    fontVariantNumeric: "tabular-nums",
                    pointerEvents: "none",
                    whiteSpace: "nowrap",
                  }}
                >
                  {previewMode === "cutGuides"
                    ? `12h Index · ${stock.shortLabel} · 15 mm Spindle`
                    : `Gate 12h · Frame ${String(liveGateFrame + 1).padStart(2, "0")} / ${String(frameCount).padStart(2, "0")}`}
                </div>
              )}
            </div>

            {/* Transport & Telemetry Bar */}
            <div
              style={{
                width: "100%",
                display: "flex",
                alignItems: "center",
                gap: 8,
                padding: "7px 10px",
                borderRadius: 11,
                background: "var(--panel, #1b1b1e)",
                border: "1px solid var(--border, rgba(255,255,255,0.08))",
              }}
            >
              <button
                type="button"
                disabled={previewMode === "cutGuides"}
                onClick={() => setIsPlaying((p) => !p)}
                aria-label={isPlaying ? "Pause spin" : "Play spin"}
                style={{
                  ...miniBtnStyle,
                  background: isPlaying ? "var(--panel-3, #303036)" : "var(--accent-strong, #0ea5e9)",
                  color: isPlaying ? "var(--text, #f2f2f5)" : "var(--accent-on, #ffffff)",
                  padding: "0 10px",
                  opacity: previewMode === "cutGuides" ? 0.45 : 1,
                }}
              >
                {isPlaying ? <IconPause size={12} /> : <IconPlay size={12} />}
              </button>

              <button
                type="button"
                onClick={() => setSpinDirection((d) => (d === "cw" ? "ccw" : "cw"))}
                style={miniBtnStyle}
                title="Toggle Clockwise / Counter-Clockwise"
              >
                <IconReset size={11} />
                <span>{spinDirection.toUpperCase()}</span>
              </button>

              <button
                type="button"
                onClick={() => setShowGuides((g) => !g)}
                style={{
                  ...miniBtnStyle,
                  borderColor: showGuides ? "var(--accent, #38bdf8)" : undefined,
                  color: showGuides ? "var(--accent, #38bdf8)" : "var(--muted, #9898a2)",
                }}
              >
                Guides
              </button>

              <div style={{ flex: 1 }} />
              <span
                style={{
                  fontSize: 11.5,
                  color: "var(--muted, #9898a2)",
                  fontVariantNumeric: "tabular-nums",
                }}
              >
                Shutter &le; 1/{shutterDenom} s
              </span>
            </div>
          </div>

          {/* Right Controls Panel (344px) */}
          <div
            style={{
              width: 344,
              flexShrink: 0,
              borderLeft: "1px solid var(--border, rgba(255,255,255,0.08))",
              overflowY: "auto",
              padding: 14,
              display: "flex",
              flexDirection: "column",
              gap: 13,
            }}
          >
            {/* Source Switcher */}
            <div style={{ display: "flex", flexDirection: "column", gap: 8 }}>
              <div style={segmentedWrapStyle}>
                {(
                  [
                    ["preset", "Presets"],
                    ["activeProject", "Current Disc"],
                    ["importedStrip", "Import Strip"],
                  ] as const
                ).map(([kind, label]) => {
                  const active = sourceKind === kind;
                  return (
                    <button
                      key={kind}
                      type="button"
                      onClick={() => setSourceKind(kind)}
                      style={{
                        flex: 1,
                        height: 25,
                        borderRadius: 6,
                        border: "none",
                        background: active ? "var(--seg-active, #3a3a41)" : "transparent",
                        color: active ? "var(--text, #f2f2f5)" : "var(--muted, #9898a2)",
                        fontSize: 11.5,
                        fontWeight: active ? 600 : 500,
                        cursor: "pointer",
                      }}
                    >
                      {label}
                    </button>
                  );
                })}
              </div>

              {sourceKind === "preset" && (
                <>
                  <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 6 }}>
                    {(
                      [
                        ["cosmicOrbit", "Cosmic Orbit"],
                        ["sacredMandala", "Sacred Mandala"],
                        ["sculpted3DSpin", "3D Sculpted Spin"],
                        ["wavePulse", "Wave Pulse"],
                      ] as const
                    ).map(([id, label]) => {
                      const selected = artPreset === id;
                      return (
                        <button
                          key={id}
                          type="button"
                          onClick={() => setArtPreset(id)}
                          style={{
                            height: 28,
                            padding: "0 9px",
                            borderRadius: 7,
                            border: `1px solid ${
                              selected ? "transparent" : "var(--border, rgba(255,255,255,0.08))"
                            }`,
                            background: selected ? "var(--accent-strong, #0ea5e9)" : "var(--panel-2, #252529)",
                            color: selected ? "var(--accent-on, #ffffff)" : "var(--text, #f2f2f5)",
                            fontSize: 11.5,
                            fontWeight: 500,
                            textAlign: "left",
                            cursor: "pointer",
                          }}
                        >
                          {label}
                        </button>
                      );
                    })}
                  </div>
                  {artPreset === "sculpted3DSpin" && (
                    <div style={controlRowStyle}>
                      <span style={fieldLabelStyle}>3D Shape</span>
                      <select
                        value={sculptedShape}
                        onChange={(e) => setSculptedShape(e.target.value as ExtendedShapeId)}
                        style={selectStyle}
                      >
                        {EXTENDED_SHAPES.map((s) => (
                          <option key={s.id} value={s.id}>
                            {s.label}
                          </option>
                        ))}
                      </select>
                    </div>
                  )}
                </>
              )}

              {sourceKind === "activeProject" && (
                <div
                  style={{
                    padding: 9,
                    borderRadius: 8,
                    background: "var(--panel-2, #252529)",
                    border: "1px solid var(--border, rgba(255,255,255,0.08))",
                    fontSize: 11.5,
                    color: "var(--muted, #9898a2)",
                    lineHeight: 1.4,
                  }}
                >
                  <div style={{ color: "var(--text, #f2f2f5)", fontWeight: 600, marginBottom: 2 }}>
                    {activeDoc?.title || "Active Studio Disc"}
                  </div>
                  Renders {frameCount} rotated 3D snapshots from your active disc layers around the spindle ring.
                </div>
              )}

              {sourceKind === "importedStrip" && (
                <div style={{ display: "flex", flexDirection: "column", gap: 6 }}>
                  <input
                    ref={fileInputRef}
                    type="file"
                    accept="image/*"
                    multiple
                    onChange={(e) => void handleImportFiles(e)}
                    style={{ display: "none" }}
                  />
                  <button
                    type="button"
                    onClick={() => fileInputRef.current?.click()}
                    style={{
                      display: "flex",
                      alignItems: "center",
                      gap: 8,
                      padding: "9px 10px",
                      borderRadius: 8,
                      border: "1px dashed var(--border-strong, rgba(255,255,255,0.18))",
                      background: "var(--panel-2, #252529)",
                      color: "var(--text, #f2f2f5)",
                      fontSize: 12,
                      cursor: "pointer",
                      textAlign: "left",
                    }}
                  >
                    <IconImport size={15} style={{ color: "var(--accent, #38bdf8)", flexShrink: 0 }} />
                    <div style={{ minWidth: 0 }}>
                      <div style={{ fontWeight: 500, overflow: "hidden", textOverflow: "ellipsis" }}>
                        {importLabel || "Import Frame Strip or Images…"}
                      </div>
                      <div style={{ fontSize: 10.5, color: "var(--muted, #9898a2)" }}>
                        Multi-file PNG/JPG sequence or horizontal sprite strip
                      </div>
                    </div>
                  </button>
                  {importedFrames.length > 0 && (
                    <button
                      type="button"
                      onClick={() => {
                        setImportedFrames([]);
                        setImportLabel(null);
                      }}
                      style={{ ...miniBtnStyle, alignSelf: "flex-end", color: "var(--danger, #f87171)" }}
                    >
                      <IconTrash size={11} />
                      <span>Clear Frames</span>
                    </button>
                  )}
                </div>
              )}
            </div>

            <div style={dividerStyle} />

            {/* Look & Ring Text */}
            <div style={{ display: "flex", flexDirection: "column", gap: 8 }}>
              <div style={controlRowStyle}>
                <span style={fieldLabelStyle}>Palette</span>
                <select
                  value={palette}
                  onChange={(e) => setPalette(e.target.value as ZoetropePaletteId)}
                  style={selectStyle}
                >
                  {(Object.keys(PALETTES) as ZoetropePaletteId[]).map((key) => (
                    <option key={key} value={key}>
                      {PALETTES[key].label}
                    </option>
                  ))}
                </select>
              </div>
              <div style={controlRowStyle}>
                <span style={fieldLabelStyle}>Title Ring</span>
                <input
                  type="text"
                  value={title}
                  onChange={(e) => setTitle(e.target.value)}
                  placeholder="HOLODISC"
                  style={textInputStyle}
                />
              </div>
              <div style={controlRowStyle}>
                <span style={fieldLabelStyle}>Subtitle</span>
                <input
                  type="text"
                  value={subtitle}
                  onChange={(e) => setSubtitle(e.target.value)}
                  placeholder="OPTICAL ZOETROPE · 1:1"
                  style={textInputStyle}
                />
              </div>
            </div>

            <div style={dividerStyle} />

            {/* Stock Presets */}
            <div style={{ display: "flex", flexDirection: "column", gap: 8 }}>
              <div style={controlRowStyle}>
                <span style={fieldLabelStyle}>Disc Stock</span>
                <select
                  value={stockPreset}
                  onChange={(e) => {
                    const next = e.target.value as ZoetropeStockPreset;
                    setStockPreset(next);
                    if (next === "sticker") setIncludeBleed(true);
                  }}
                  style={selectStyle}
                >
                  <option value="verbatim">Verbatim Printable (22–118 mm)</option>
                  <option value="standard">Standard Hub (40–118 mm)</option>
                  <option value="sticker">Full Sticker (15–118 mm)</option>
                  <option value="custom">Custom Inner / Outer mm</option>
                </select>
              </div>
              {stockPreset === "custom" && (
                <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 8 }}>
                  <label style={{ display: "flex", flexDirection: "column", gap: 3, fontSize: 11 }}>
                    <span style={{ color: "var(--muted, #9898a2)" }}>Inner Ø (mm)</span>
                    <input
                      type="number"
                      min={15}
                      max={115}
                      step={0.5}
                      value={customInnerMm}
                      onChange={(e) => setCustomInnerMm(Number(e.target.value))}
                      style={textInputStyle}
                    />
                  </label>
                  <label style={{ display: "flex", flexDirection: "column", gap: 3, fontSize: 11 }}>
                    <span style={{ color: "var(--muted, #9898a2)" }}>Outer Ø (mm)</span>
                    <input
                      type="number"
                      min={20}
                      max={119}
                      step={0.5}
                      value={customOuterMm}
                      onChange={(e) => setCustomOuterMm(Number(e.target.value))}
                      style={textInputStyle}
                    />
                  </label>
                </div>
              )}
            </div>

            <div style={dividerStyle} />

            {/* Speed, Frame Count (8–24) & Sync */}
            <div style={{ display: "flex", flexDirection: "column", gap: 9 }}>
              <div style={controlRowStyle}>
                <span style={fieldLabelStyle}>Camera FPS</span>
                <div style={{ ...segmentedWrapStyle, flex: 1 }}>
                  {FPS_PRESETS.map((fps) => {
                    const active = targetFps === fps;
                    return (
                      <button
                        key={fps}
                        type="button"
                        onClick={() => setTargetFps(fps)}
                        style={{
                          flex: 1,
                          height: 23,
                          borderRadius: 5,
                          border: "none",
                          background: active ? "var(--seg-active, #3a3a41)" : "transparent",
                          color: active ? "var(--text, #f2f2f5)" : "var(--muted, #9898a2)",
                          fontSize: 11,
                          fontWeight: active ? 600 : 500,
                          fontVariantNumeric: "tabular-nums",
                          cursor: "pointer",
                        }}
                      >
                        {fps}
                      </button>
                    );
                  })}
                </div>
              </div>

              <div style={{ display: "flex", flexDirection: "column", gap: 4 }}>
                <div style={{ display: "flex", justifyContent: "space-between", fontSize: 11.5 }}>
                  <span style={{ color: "var(--muted, #9898a2)" }}>Frames (8–24)</span>
                  <span style={{ fontWeight: 600, fontVariantNumeric: "tabular-nums" }}>
                    {frameCount}
                  </span>
                </div>
                <input
                  type="range"
                  min={8}
                  max={24}
                  step={1}
                  value={frameCount}
                  onChange={(e) => setFrameCount(Math.max(8, Math.min(24, Number(e.target.value))))}
                  style={{ width: "100%", accentColor: "var(--accent, #38bdf8)" }}
                />
              </div>

              <div style={{ display: "flex", flexDirection: "column", gap: 5 }}>
                <div style={{ display: "flex", justifyContent: "space-between", fontSize: 11.5 }}>
                  <span style={{ color: "var(--muted, #9898a2)" }}>Turntable RPM</span>
                  <span style={{ fontWeight: 600, fontVariantNumeric: "tabular-nums" }}>
                    {Math.round(rpm)} RPM
                  </span>
                </div>
                <input
                  type="range"
                  min={20}
                  max={400}
                  step={1}
                  value={rpm}
                  onChange={(e) => setRpm(Number(e.target.value))}
                  style={{ width: "100%", accentColor: "var(--accent, #38bdf8)" }}
                />
                <div style={{ display: "flex", gap: 5 }}>
                  {RPM_PRESETS.map((p) => {
                    const selected = Math.abs(rpm - p.rpm) < 0.6;
                    return (
                      <button
                        key={p.label}
                        type="button"
                        onClick={() => {
                          setRpm(p.rpm);
                          setTargetFps(p.suggestedFps);
                          setFrameCount(Math.max(8, Math.min(24, p.suggestedFrames)));
                        }}
                        style={{
                          flex: 1,
                          height: 24,
                          borderRadius: 6,
                          border: `1px solid ${
                            selected ? "transparent" : "var(--border, rgba(255,255,255,0.08))"
                          }`,
                          background: selected ? "var(--accent-strong, #0ea5e9)" : "var(--panel-2, #252529)",
                          color: selected ? "var(--accent-on, #ffffff)" : "var(--muted, #9898a2)",
                          fontSize: 11,
                          fontWeight: 500,
                          fontVariantNumeric: "tabular-nums",
                          cursor: "pointer",
                        }}
                      >
                        {p.label}
                      </button>
                    );
                  })}
                </div>
              </div>

              {!isLocked && (
                <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", gap: 8 }}>
                  <span style={{ fontSize: 11, color: "var(--warn, #fbbf24)", fontVariantNumeric: "tabular-nums" }}>
                    Drift {driftDeg >= 0 ? "+" : ""}
                    {driftDeg.toFixed(1)}°/step
                  </span>
                  <button type="button" onClick={handleAutoSyncRpm} style={miniBtnStyle}>
                    Auto-Sync RPM
                  </button>
                </div>
              )}
            </div>

            <div style={dividerStyle} />

            {/* Print & Ring Options */}
            <div style={{ display: "flex", flexDirection: "column", gap: 6 }}>
              <div style={{ display: "grid", gridTemplateColumns: "1fr 1fr", gap: 6 }}>
                <select
                  aria-label="Paper size"
                  value={paperSize}
                  onChange={(e) => setPaperSize(e.target.value as ZoetropePaperSize)}
                  style={selectStyle}
                >
                  <option value="usLetter">US Letter</option>
                  <option value="a4">A4</option>
                </select>
                <select
                  aria-label="Sheet layout"
                  value={sheetLayout}
                  onChange={(e) => setSheetLayout(e.target.value as ZoetropeSheetLayout)}
                  style={selectStyle}
                >
                  <option value="oneUp">1-Up Centered</option>
                  <option value="twoUp">2-Up Stacked</option>
                </select>
              </div>

              {(
                [
                  ["Outer Strobe Rim", includeOuterStrobeRim, setIncludeOuterStrobeRim],
                  ["Middle Counter-Track", includeMiddleRing, setIncludeMiddleRing],
                  ["Hub Ring Text", includeHubBadge, setIncludeHubBadge],
                  ["Cut Guides & Crosshair", includeCutGuides, setIncludeCutGuides],
                  ["1.0 mm Ink Bleed", includeBleed, setIncludeBleed],
                ] as const
              ).map(([label, checked, setter]) => (
                <label
                  key={label}
                  style={{
                    display: "flex",
                    alignItems: "center",
                    justifyContent: "space-between",
                    fontSize: 11.5,
                    color: "var(--muted, #9898a2)",
                    cursor: "pointer",
                  }}
                >
                  <span>{label}</span>
                  <input
                    type="checkbox"
                    checked={checked}
                    onChange={(e) => setter(e.target.checked)}
                    style={{ accentColor: "var(--accent, #38bdf8)" }}
                  />
                </label>
              ))}
            </div>

            {/* Live Strobe Frequency & Frame-Aspect Validation Warnings */}
            {warnings.length > 0 && (
              <div
                style={{
                  display: "flex",
                  flexDirection: "column",
                  gap: 6,
                  padding: 9,
                  borderRadius: 8,
                  background: "var(--panel-2, #252529)",
                  border: "1px solid var(--border, rgba(255,255,255,0.08))",
                }}
              >
                {warnings.map((w) => (
                  <div
                    key={w.id}
                    style={{
                      fontSize: 11,
                      lineHeight: 1.38,
                      color: w.severity === "caution" ? "var(--warn, #fbbf24)" : "var(--muted, #9898a2)",
                    }}
                  >
                    {w.severity === "caution" ? "Warning: " : "Note: "}
                    {w.message}
                  </div>
                ))}
              </div>
            )}
          </div>
        </div>

        {/* Footer Action Bar (macOS ZoetropeDecalSheetView parity) */}
        <div className="modal-footer burn-mac-footer">
          <div
            style={{
              fontSize: 11.5,
              color: feedback ? "var(--success)" : "var(--muted)",
              whiteSpace: "nowrap",
              overflow: "hidden",
              textOverflow: "ellipsis",
            }}
          >
            {feedback || "1:1 Scale (120 mm) · 600 DPI PNG · Vector SVG · Printable PDF"}
          </div>

          <div className="burn-mac-footer-right" style={{ flexShrink: 0 }}>
            <button type="button" className="btn btn-compact" onClick={onClose}>
              Done
            </button>
            <button type="button" className="btn btn-compact" onClick={handleExportSvg}>
              <IconImport size={12} />
              <span>Export SVG</span>
            </button>
            <button type="button" className="btn btn-compact" onClick={handleExportPng600}>
              <IconImage size={12} />
              <span>Export PNG…</span>
            </button>
            <button type="button" className="btn btn-compact" onClick={handleExportPrintableHtml}>
              <IconFilePdf size={12} />
              <span>Export PDF…</span>
            </button>
            <button type="button" className="btn btn-compact btn-primary" onClick={handlePrint1To1}>
              <IconPrinter size={12} />
              <span>Print…</span>
            </button>
          </div>
        </div>
      </div>
    </div>
  );
}

const dividerStyle: CSSProperties = {
  height: 1,
  background: "var(--border, rgba(255,255,255,0.08))",
  flexShrink: 0,
};

const segmentedWrapStyle: CSSProperties = {
  display: "flex",
  padding: 2,
  borderRadius: 7,
  background: "var(--seg-track, #121215)",
  border: "1px solid var(--border, rgba(255,255,255,0.08))",
  gap: 2,
};

const controlRowStyle: CSSProperties = {
  display: "flex",
  alignItems: "center",
  gap: 8,
};

const fieldLabelStyle: CSSProperties = {
  width: 72,
  flexShrink: 0,
  fontSize: 11.5,
  color: "var(--muted, #9898a2)",
};

const selectStyle: CSSProperties = {
  flex: 1,
  minWidth: 0,
  height: 28,
  padding: "0 8px",
  borderRadius: 6,
  border: "1px solid var(--border-strong, rgba(255,255,255,0.14))",
  background: "var(--panel-2, #252529)",
  color: "var(--text, #f2f2f5)",
  fontSize: 12,
  outline: "none",
};

const textInputStyle: CSSProperties = {
  flex: 1,
  minWidth: 0,
  height: 28,
  padding: "0 8px",
  borderRadius: 6,
  border: "1px solid var(--border-strong, rgba(255,255,255,0.14))",
  background: "var(--surface-input, var(--panel-2))",
  color: "var(--text, #f2f2f5)",
  fontSize: 12,
  outline: "none",
};

const miniBtnStyle: CSSProperties = {
  display: "inline-flex",
  alignItems: "center",
  gap: 5,
  height: 25,
  padding: "0 9px",
  borderRadius: 6,
  border: "1px solid var(--border-strong, rgba(255,255,255,0.14))",
  background: "var(--panel-2, #252529)",
  color: "var(--text, #f2f2f5)",
  fontSize: 11.5,
  fontWeight: 500,
  cursor: "pointer",
};

const iconSquareBtnStyle: CSSProperties = {
  display: "inline-flex",
  alignItems: "center",
  justifyContent: "center",
  width: 28,
  height: 28,
  borderRadius: 7,
  border: "1px solid var(--border, rgba(255,255,255,0.08))",
  background: "var(--panel-2, #252529)",
  color: "var(--muted, #9898a2)",
  cursor: "pointer",
  padding: 0,
};
