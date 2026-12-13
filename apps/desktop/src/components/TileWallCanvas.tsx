import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import type { DiscFormat } from "@holodisc/optical/dvd";
import { TINT_WAVE_SHIFT_NM, wavelengthToRgb } from "../lib/spectralTint";
import { stereoEyePreviewTiltDeg, type WallOverviewSurface } from "../lib/studioEngine";
import type { StereoEyePreview, StereoViewPreset, TileGridConfig } from "../lib/studioTypes";
import type { TileWallMetrics } from "../lib/tileWall";
import {
  computeTileWallMetrics,
  tileCenterWallMm,
  tileEffectiveLight,
  tileLabel,
} from "../lib/tileWall";

interface TileWallCanvasProps {
  surface: WallOverviewSurface;
  grid: TileGridConfig;
  format: DiscFormat;
  tiltDeg: number;
  azimuthDeg: number;
  cameraPitchDeg: number;
  /** Studio lamp elevation in degrees (doc.lightElevationDeg). Default 35. */
  lightElevationDeg?: number;
  stereoEye?: StereoEyePreview;
  /** Stereo view preset (`doc.stereoViewPreset`) that sets the eye preview angle, like the disc canvas. */
  stereoViewPreset?: StereoViewPreset | null;
  onCameraChange: (tiltDeg: number, azimuthDeg: number, pitchDeg: number) => void;
  onSelectTile: (col: number, row: number, inspectTile?: boolean) => void;
}

/** Logical edge (CSS px) of the square wall raster; the backing store is this × devicePixelRatio (max 2). */
const WALL_LOGICAL_PX = 640;

/** Offscreen copy of the wall master pixels. It is reused while the backing-store size stays the same. */
interface WallMasterRaster {
  size: number;
  canvas: OffscreenCanvas | HTMLCanvasElement;
  ctx: OffscreenCanvasRenderingContext2D | CanvasRenderingContext2D;
  image: ImageData;
}

interface WallMasterCache {
  raster: WallMasterRaster | null;
  /** Size, format, tilt, eye, stereo preset and wall geometry of the pixels in `raster`. */
  key: string;
  /** Surface the pixels in `raster` were rendered from. */
  surface: WallOverviewSurface | null;
  /** Per-tile spotlight azimuths (radians, row-major) the pixels in `raster` used. */
  tileAzRad: Float32Array;
  /** Scratch table for the next render; swapped with `tileAzRad` after a re-raster. */
  spareAzRad: Float32Array;
}

function createWallMasterRaster(size: number): WallMasterRaster | null {
  if (typeof OffscreenCanvas !== "undefined") {
    try {
      const canvas = new OffscreenCanvas(size, size);
      const ctx = canvas.getContext("2d");
      if (ctx) return { size, canvas, ctx, image: ctx.createImageData(size, size) };
    } catch {
      // Some WebKitGTK builds expose OffscreenCanvas without a 2D context: use a detached canvas.
    }
  }
  if (typeof document === "undefined") return null;
  const canvas = document.createElement("canvas");
  canvas.width = size;
  canvas.height = size;
  const ctx = canvas.getContext("2d");
  return ctx ? { size, canvas, ctx, image: ctx.createImageData(size, size) } : null;
}

/** Free the backing store now: WebKit keeps detached canvas memory until a later GC. */
function releaseWallMasterRaster(raster: WallMasterRaster | null | undefined): void {
  if (!raster) return;
  raster.canvas.width = 0;
  raster.canvas.height = 0;
}

function sameSamples(a: ArrayLike<number>, b: ArrayLike<number>): boolean {
  if (a === b) return true;
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) return false;
  }
  return true;
}

/**
 * The app rebuilds the wall surface on every document edit (tile selection, burn status), usually
 * with identical samples. Compare the samples so those edits do not re-raster the wall master.
 */
function sameWallRaster(a: WallOverviewSurface, b: WallOverviewSurface): boolean {
  return (
    a === b ||
    (a.size === b.size &&
      sameSamples(a.brightness, b.brightness) &&
      sameSamples(a.depth, b.depth) &&
      sameSamples(a.tint, b.tint))
  );
}

/** Canvas pixels per wall millimetre (5% padding on each side), shared by the master and the overlay. */
function wallPxPerMm(size: number, metrics: TileWallMetrics): number {
  const maxWall = Math.max(metrics.wallWidthMm, metrics.wallHeightMm);
  const padPx = size * 0.05;
  return (size - padPx * 2) / maxWall;
}

function readWallDpr(): number {
  return typeof window === "undefined" ? 1 : Math.min(2, window.devicePixelRatio || 1);
}

/**
 * devicePixelRatio (max 2) for the wall raster. A resolution media query and window resizes follow
 * monitor moves and display-scale or zoom changes. Some engines skip the media query event (headless
 * Chromium DPR emulation does), so the returned `resync` also re-reads the ratio on demand.
 */
function useWallDpr(): [number, () => void] {
  const [dpr, setDpr] = useState(readWallDpr);
  const resync = useCallback(() => setDpr(readWallDpr()), []);
  useEffect(() => {
    if (typeof window === "undefined") return;
    let query: MediaQueryList | null = null;
    let armedRatio = 0;
    const unwatch = () => {
      if (!query) return;
      if (typeof query.removeEventListener === "function") query.removeEventListener("change", sync);
      else query.removeListener(sync);
      query = null;
    };
    const sync = () => {
      resync();
      const ratio = window.devicePixelRatio || 1;
      if (ratio === armedRatio || typeof window.matchMedia !== "function") return;
      // The query stops matching when the ratio changes; re-arm it for the new ratio.
      unwatch();
      armedRatio = ratio;
      query = window.matchMedia(`(resolution: ${ratio}dppx), (-webkit-device-pixel-ratio: ${ratio})`);
      // Older WebKit engines only expose the legacy MediaQueryList listener API.
      if (typeof query.addEventListener === "function") query.addEventListener("change", sync);
      else query.addListener(sync);
    };
    sync();
    window.addEventListener("resize", sync);
    return () => {
      window.removeEventListener("resize", sync);
      unwatch();
    };
  }, [resync]);
  return [dpr, resync];
}

/**
 * Fill `data` (RGBA, `size × size`) with the pixel-exact wall diffraction field masked strictly to
 * the N×M physical disc annuli. Hover, selection and status rings are drawn on top of it later.
 */
function rasterizeWallMaster(
  data: Uint8ClampedArray,
  size: number,
  surface: WallOverviewSurface,
  metrics: TileWallMetrics,
  tileAzRad: Float32Array,
  format: DiscFormat,
  tiltDeg: number,
  stereoEye: StereoEyePreview,
  stereoViewPreset: StereoViewPreset | null | undefined,
): void {
  const pxPerMm = wallPxPerMm(size, metrics);
  const cx0 = size * 0.5;
  const cy0 = size * 0.5;

  // Same stereo eye convention as the disc canvas preview field (macOS StereoViewPreset.eyePreviewTiltDeg):
  // Left Eye = +τ, so raised geometry shifts toward +x. Like the disc canvas, the eye adds parallax only and
  // no longer fakes a color shift. Center (0°) pixels are unchanged.
  const eyeTiltDeg = stereoEyePreviewTiltDeg(stereoEye, stereoViewPreset);
  const tiltFactor = tiltDeg / 30.0;
  const parallaxGain = Math.tan(((tiltDeg + eyeTiltDeg) * Math.PI) / 180) * 1.15;

  const S = surface.size;
  const sHalf = S * 0.5;
  const { brightness, depth, tint } = surface;
  const wallScale = metrics.wallScale;
  const pitch = metrics.pitchMm;
  const cols = metrics.cols;
  const rows = metrics.rows;
  const halfCols = (cols - 1) * 0.5;
  const halfRows = (rows - 1) * 0.5;

  const baseR = format === "dvdr" ? 26 : 19;
  const baseG = format === "dvdr" ? 26 : 21;
  const baseB = format === "dvdr" ? 40 : 32;

  for (let py = 0; py < size; py++) {
    const wy = (cy0 - py) / pxPerMm;
    // Candidate nearest row
    const row = Math.round(halfRows - wy / pitch);
    const rowOff = py * size;
    if (row < 0 || row >= rows) {
      for (let px = 0; px < size; px++) {
        const p4 = (rowOff + px) * 4;
        data[p4] = 8;
        data[p4 + 1] = 9;
        data[p4 + 2] = 13;
        data[p4 + 3] = 255;
      }
      continue;
    }
    // Row invariants: tile-center Y offset, master surface row and spotlight table row
    const tcy = (halfRows - row) * pitch;
    const ly = wy - tcy;
    const designY = wy / wallScale;
    const sy0 = Math.round(sHalf - (designY / 60.0) * sHalf);
    const syOff = sy0 >= 0 && sy0 < S ? sy0 * S : -1;
    const azRowOff = row * cols;

    for (let px = 0; px < size; px++) {
      const p4 = (rowOff + px) * 4;
      const wx = (px - cx0) / pxPerMm;
      const col = Math.round(wx / pitch + halfCols);
      if (col < 0 || col >= cols) {
        data[p4] = 8;
        data[p4 + 1] = 9;
        data[p4 + 2] = 13;
        data[p4 + 3] = 255;
        continue;
      }

      const tcx = (col - halfCols) * pitch;
      const lx = wx - tcx;
      const rMm = Math.hypot(lx, ly);

      if (rMm > 60.0) {
        // Dark matte gallery wall backing inside frame
        data[p4] = 10;
        data[p4 + 1] = 11;
        data[p4 + 2] = 16;
        data[p4 + 3] = 255;
        continue;
      }
      if (rMm < 7.5) {
        // Spindle hole
        data[p4] = 6;
        data[p4 + 1] = 7;
        data[p4 + 2] = 10;
        data[p4 + 3] = 255;
        continue;
      }
      if (rMm < 23.0) {
        // Clear polycarbonate center hub
        const shade = rMm < 15.0 ? 34 : 20;
        data[p4] = shade;
        data[p4 + 1] = shade + 2;
        data[p4 + 2] = shade + 6;
        data[p4 + 3] = 255;
        continue;
      }

      // Sample wall master cartesian surface in [-60, +60] mm design space
      const designX = wx / wallScale;
      const sx0 = Math.round(sHalf + (designX / 60.0) * sHalf);

      let bVal = 0;
      let zVal = 0;
      let tintCode = 0;
      if (syOff >= 0 && sx0 >= 0 && sx0 < S) {
        zVal = depth[syOff + sx0] ?? 0;
        // Subtle horizontal binocular parallax shift in wall space
        const shiftDesignX = (zVal * parallaxGain) / wallScale;
        const sx = Math.max(0, Math.min(S - 1, Math.round(sHalf + ((designX - shiftDesignX) / 60.0) * sHalf)));
        const sIdx = syOff + sx;
        bVal = brightness[sIdx] ?? 0;
        zVal = depth[sIdx] ?? zVal;
        tintCode = tint[sIdx] ?? 0;
      }

      const theta = Math.atan2(ly, lx);
      const rel = theta - tileAzRad[azRowOff + col];
      const absSinRel = Math.abs(Math.sin(rel));
      const radialNorm = (rMm - 23.0) / 37.0;

      let rCol = baseR + radialNorm * 10;
      let gCol = baseG + radialNorm * 11;
      let bCol = baseB + radialNorm * 14;

      // Subtle physical metallic sheen across blank BD-R disc surface
      const sheen = Math.pow(absSinRel, 2.2) * 16;
      rCol += sheen * 0.72;
      gCol += sheen * 0.85;
      bCol += sheen * 1.15;

      if (bVal > 0.015 && rMm <= 58.3) {
        const tang = Math.pow(absSinRel, 0.45);
        const wave =
          468 +
          Math.sin(rel * 1.1 + tiltFactor * 1.45 + zVal * 0.045) * 96 +
          radialNorm * 38 +
          (TINT_WAVE_SHIFT_NM[tintCode] ?? 0);
        const [sr, sg, sb] = wavelengthToRgb(Math.max(400, Math.min(690, wave)));
        const gain = bVal * (0.60 + 0.82 * tang);
        const whiteMix = tintCode === 0 ? 0.30 : 0.14;
        rCol += (sr * (1 - whiteMix) + whiteMix) * gain * 244;
        gCol += (sg * (1 - whiteMix) + whiteMix) * gain * 244;
        bCol += (sb * (1 - whiteMix) + whiteMix) * gain * 250;
      }

      // Crisp bevelled disc rim highlight
      if (rMm >= 58.8) {
        rCol += 58;
        gCol += 64;
        bCol += 76;
      }

      data[p4] = Math.min(255, Math.max(0, rCol));
      data[p4 + 1] = Math.min(255, Math.max(0, gCol));
      data[p4 + 2] = Math.min(255, Math.max(0, bCol));
      data[p4 + 3] = 255;
    }
  }
}

/**
 * High-speed 60 fps multi-disc framed holographic wall preview supporting up to 12×12 (144 discs).
 * Renders physical 120 mm discs with clear 24 mm center hubs, inter-disc framing gaps, continuous
 * wall-scale rainbow diffraction, spotlight convergence, and interactive click-to-inspect tiles.
 * The ~1.6M-pixel master raster is cached offscreen; hover and selection only re-composite on top.
 */
export function TileWallCanvas({
  surface,
  grid,
  format,
  tiltDeg,
  azimuthDeg,
  cameraPitchDeg,
  lightElevationDeg = 35,
  stereoEye = "center",
  stereoViewPreset = null,
  onCameraChange,
  onSelectTile,
}: TileWallCanvasProps) {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const masterRef = useRef<WallMasterCache | null>(null);
  const [hovered, setHovered] = useState<{ col: number; row: number } | null>(null);
  const [dpr, resyncDpr] = useWallDpr();
  const size = Math.round(WALL_LOGICAL_PX * dpr);
  const dragRef = useRef<{
    x: number;
    y: number;
    tilt: number;
    az: number;
    pitch: number;
    moved: boolean;
  } | null>(null);

  const metrics = useMemo(() => computeTileWallMetrics(grid), [grid]);

  const hitTestTile = (clientX: number, clientY: number): { col: number; row: number } | null => {
    const canvas = canvasRef.current;
    if (!canvas) return null;
    const rect = canvas.getBoundingClientRect();
    const nx = ((clientX - rect.left) / Math.max(1, rect.width)) * 2 - 1;
    const ny = 1 - ((clientY - rect.top) / Math.max(1, rect.height)) * 2;

    const padFrac = 0.90;
    const maxWall = Math.max(metrics.wallWidthMm, metrics.wallHeightMm);
    const halfSpanMm = (maxWall * 0.5) / padFrac;
    const wx = nx * halfSpanMm;
    const wy = ny * halfSpanMm;

    let best: { col: number; row: number; d: number } | null = null;
    for (let row = 0; row < metrics.rows; row++) {
      for (let col = 0; col < metrics.cols; col++) {
        const { cx, cy } = tileCenterWallMm(grid, col, row);
        const d = Math.hypot(wx - cx, wy - cy);
        if (d <= 62 && (!best || d < best.d)) {
          best = { col, row, d };
        }
      }
    }
    return best ? { col: best.col, row: best.row } : null;
  };

  // 1. Wall master raster: optical inputs only, so hover never re-runs it. Tile selection and burn
  //    status give `grid` and `surface` new identities, so compare the pixel inputs first and only
  //    re-raster the ~1.6M pixels when one of them really changed.
  useEffect(() => {
    const cache = (masterRef.current ??= {
      raster: null,
      key: "",
      surface: null,
      tileAzRad: new Float32Array(0),
      spareAzRad: new Float32Array(0),
    });
    const { cols, rows } = metrics;

    // Per-tile spotlight azimuth radians, written into the spare table (no per-frame allocation)
    if (cache.spareAzRad.length !== cols * rows) cache.spareAzRad = new Float32Array(cols * rows);
    const tileAzRad = cache.spareAzRad;
    for (let r = 0; r < rows; r++) {
      for (let c = 0; c < cols; c++) {
        const eff = tileEffectiveLight(grid, c, r, azimuthDeg, lightElevationDeg);
        tileAzRad[r * cols + c] = (eff.lightAzimuthDeg * Math.PI) / 180;
      }
    }

    const key =
      `${size}|${format}|${tiltDeg}|${stereoEye}|${stereoViewPreset ?? ""}|${cols}|${rows}|` +
      `${metrics.pitchMm}|${metrics.wallScale}|${metrics.wallWidthMm}|${metrics.wallHeightMm}`;
    if (
      cache.raster &&
      cache.surface &&
      cache.key === key &&
      sameSamples(cache.tileAzRad, tileAzRad) &&
      sameWallRaster(cache.surface, surface)
    ) {
      cache.surface = surface;
      return;
    }

    if (cache.raster?.size !== size) {
      releaseWallMasterRaster(cache.raster);
      cache.raster = createWallMasterRaster(size);
    }
    const raster = cache.raster;
    if (!raster) return;
    rasterizeWallMaster(
      raster.image.data,
      size,
      surface,
      metrics,
      tileAzRad,
      format,
      tiltDeg,
      stereoEye,
      stereoViewPreset,
    );
    raster.ctx.putImageData(raster.image, 0, 0);
    cache.spareAzRad = cache.tileAzRad;
    cache.tileAzRad = tileAzRad;
    cache.key = key;
    cache.surface = surface;
  }, [surface, grid, metrics, format, tiltDeg, azimuthDeg, lightElevationDeg, stereoEye, stereoViewPreset, size]);

  // 2. Composite: copy the cached master, then draw the frame, status rings, highlights and labels.
  //    It is declared after the master effect and also keyed on the master inputs, so it runs after
  //    every re-raster in the same commit. Hover and selection changes only run this cheap pass.
  useEffect(() => {
    // Re-read the ratio like the old per-render path did; a change re-renders at the new size.
    resyncDpr();
    const canvas = canvasRef.current;
    if (!canvas) return;
    if (canvas.width !== size || canvas.height !== size) {
      canvas.width = size;
      canvas.height = size;
    }
    const master = masterRef.current?.raster;
    const ctx = canvas.getContext("2d");
    if (!master || !ctx) return;
    ctx.drawImage(master.canvas, 0, 0);

    const pxPerMm = wallPxPerMm(size, metrics);
    const frameW = metrics.wallWidthMm * pxPerMm;
    const frameH = metrics.wallHeightMm * pxPerMm;
    const cx0 = size * 0.5;
    const cy0 = size * 0.5;

    // Gallery frame border & interactive per-tile status rings (active, hovered, burned)
    ctx.strokeStyle = "rgba(148, 163, 184, 0.28)";
    ctx.lineWidth = Math.max(1.5, dpr);
    ctx.strokeRect(
      cx0 - frameW * 0.5 - 6 * dpr,
      cy0 - frameH * 0.5 - 6 * dpr,
      frameW + 12 * dpr,
      frameH + 12 * dpr,
    );

    const discR = 60 * pxPerMm;
    const showAllLabels = Math.max(metrics.cols, metrics.rows) <= 6;

    for (const tile of surface.tiles) {
      const tx = cx0 + tile.centerXMm * pxPerMm;
      const ty = cy0 - tile.centerYMm * pxPerMm;
      const isActive = tile.col === grid.activeCol && tile.row === grid.activeRow;
      const isHover = hovered && hovered.col === tile.col && hovered.row === tile.row;

      if (tile.status === "burned") {
        ctx.beginPath();
        ctx.arc(tx, ty, discR, 0, Math.PI * 2);
        ctx.strokeStyle = "rgba(74, 222, 128, 0.72)";
        ctx.lineWidth = Math.max(1.5, dpr * 1.4);
        ctx.stroke();
      } else if (tile.status === "empty") {
        ctx.beginPath();
        ctx.arc(tx, ty, discR, 0, Math.PI * 2);
        ctx.fillStyle = "rgba(5, 6, 10, 0.42)";
        ctx.fill();
      }

      if (isActive || isHover) {
        ctx.beginPath();
        ctx.arc(tx, ty, discR + 1.2 * dpr, 0, Math.PI * 2);
        ctx.strokeStyle = isActive ? "#38bdf8" : "rgba(255, 255, 255, 0.75)";
        ctx.lineWidth = Math.max(2, dpr * (isActive ? 2.2 : 1.5));
        ctx.stroke();
      }

      if (showAllLabels || isActive || isHover) {
        const fontPx = Math.max(10 * dpr, Math.min(18 * dpr, discR * 0.34));
        ctx.font = `700 ${Math.round(fontPx)}px Inter, Segoe UI, system-ui, sans-serif`;
        ctx.textAlign = "center";
        ctx.textBaseline = "middle";
        ctx.fillStyle = isActive
          ? "#38bdf8"
          : tile.status === "burned"
            ? "#4ade80"
            : tile.hasContent
              ? "rgba(248, 250, 252, 0.72)"
              : "rgba(148, 163, 184, 0.42)";
        ctx.fillText(tile.label, tx, ty);
      }
    }
  }, [
    surface,
    grid,
    metrics,
    format,
    tiltDeg,
    azimuthDeg,
    lightElevationDeg,
    stereoEye,
    stereoViewPreset,
    size,
    dpr,
    hovered,
    resyncDpr,
  ]);

  // Release the offscreen master on unmount (the wall view unmounts on every switch to Tile mode).
  useEffect(
    () => () => {
      releaseWallMasterRaster(masterRef.current?.raster);
      masterRef.current = null;
    },
    [],
  );

  const activeLabel = tileLabel(grid.activeCol, grid.activeRow);
  const hoveredLabel = hovered ? tileLabel(hovered.col, hovered.row) : null;

  return (
    <div
      style={{
        position: "relative",
        display: "flex",
        alignItems: "center",
        justifyContent: "center",
        width: "100%",
        height: "100%",
      }}
    >
      <canvas
        ref={canvasRef}
        style={{
          width: "min(620px, 76vh, 100%)",
          height: "min(620px, 76vh, 100%)",
          cursor: dragRef.current?.moved ? "grabbing" : hovered ? "pointer" : "grab",
          borderRadius: 12,
          userSelect: "none",
        }}
        onPointerDown={(e) => {
          (e.currentTarget as HTMLElement).setPointerCapture(e.pointerId);
          dragRef.current = {
            x: e.clientX,
            y: e.clientY,
            tilt: tiltDeg,
            az: azimuthDeg,
            pitch: cameraPitchDeg,
            moved: false,
          };
        }}
        onPointerMove={(e) => {
          const drag = dragRef.current;
          if (!drag) {
            const hit = hitTestTile(e.clientX, e.clientY);
            // Keep the same state object while the pointer stays on one tile: no re-render, no re-composite.
            setHovered((prev) => (prev?.col === hit?.col && prev?.row === hit?.row ? prev : hit));
            return;
          }
          const dx = e.clientX - drag.x;
          const dy = e.clientY - drag.y;
          if (Math.hypot(dx, dy) > 4) drag.moved = true;
          if (drag.moved) {
            const nextTilt = Math.max(-35, Math.min(35, drag.tilt + dx * 0.25));
            const nextAz = (drag.az + dy * 0.4 + 360) % 360;
            onCameraChange(nextTilt, nextAz, drag.pitch);
          }
        }}
        onPointerUp={(e) => {
          const drag = dragRef.current;
          dragRef.current = null;
          if (drag && !drag.moved) {
            const hit = hitTestTile(e.clientX, e.clientY);
            if (hit) {
              const alreadyActive = hit.col === grid.activeCol && hit.row === grid.activeRow;
              onSelectTile(hit.col, hit.row, alreadyActive);
            }
          }
        }}
        onPointerLeave={() => {
          setHovered(null);
        }}
      />
      <div
        className="stage-glass-pill"
        style={{
          position: "absolute",
          top: 12,
          left: 14,
          borderRadius: 999,
          padding: "5px 11px",
          fontSize: 11.5,
          display: "flex",
          alignItems: "center",
          gap: 8,
          pointerEvents: "none",
          whiteSpace: "nowrap",
        }}
      >
        <strong>
          {metrics.cols}×{metrics.rows} Wall ({(metrics.wallWidthMm / 10).toFixed(0)} ×{" "}
          {(metrics.wallHeightMm / 10).toFixed(0)} cm)
        </strong>
        <span>·</span>
        <span>
          Tile <strong className="stage-glass-accent">{hoveredLabel ?? activeLabel}</strong> — click to select, again to inspect
        </span>
      </div>
    </div>
  );
}
