/**
 * Multi-Disc Hologram Wall ("Tile Wall") Optical Geometry, Slicing, and Assembly Map Engine.
 *
 * Enables tiling any HoloDisc 3D composition across an N × M grid of standard 120 mm BD-R/DVD-R
 * discs (up to 12 × 12 = 144 discs ≈ 1.5 m × 1.5 m framed holographic mural).
 *
 * Optical design invariants:
 * - Physical millimeter continuity across inter-disc gaps and clear center hubs.
 * - Lateral (X, Y) scales by `wallScale = min(wallW, wallH) / 120` while optical Z-depth stays in
 *   physical millimeters so every tile remains razor-sharp inside the white-LED focus envelope.
 * - All wall tiles use unified horizontal parallax (`uprightTopArc`) so binocular 3D disparity is
 *   continuous across seams.
 * - Optional gallery Spotlight Convergence computes exact per-tile local light azimuth & elevation
 *   toward a single overhead point light so all tiles illuminate simultaneously.
 * - Optional 12:00 Registration Marks (`A1`..`L12` + top hairline tick) etch subtly onto the inner
 *   hub border or outer rim for exact wall assembly and orientation.
 */

import type { PlacedMeshMm } from "./stereoProjector";
import type { BurnProgress, OpticalDrive } from "../tauriBridge";
import type { StudioDocument, TileGridConfig, TileRegistrationPlacement } from "./studioTypes";

export const DISC_OUTER_DIAMETER_MM = 120.0;
export const TILE_GRID_MAX_DIM = 12;

export const DEFAULT_TILE_GRID: TileGridConfig = {
  enabled: false,
  cols: 3,
  rows: 3,
  gapMm: 6,
  activeCol: 1,
  activeRow: 1,
  registrationMarks: "innerRing",
  spotlightConvergence: true,
  spotlightDistanceMm: 1800,
  spotlightElevationMm: 1200,
  tileStatus: {},
};

export interface TileWallMetrics {
  cols: number;
  rows: number;
  gapMm: number;
  pitchMm: number;
  wallWidthMm: number;
  wallHeightMm: number;
  /** Lateral scale factor mapping single-disc [-60, +60] mm space into full wall mm space. */
  wallScale: number;
  totalTiles: number;
}

export interface TileInfo {
  col: number;
  row: number;
  label: string;
  centerXMm: number;
  centerYMm: number;
  hasContent: boolean;
  status: "burned" | "skipped" | "pending" | "empty";
}

export function normalizeTileGrid(raw?: Partial<TileGridConfig> | null): TileGridConfig {
  const cols = Math.max(1, Math.min(TILE_GRID_MAX_DIM, Math.round(raw?.cols ?? DEFAULT_TILE_GRID.cols)));
  const rows = Math.max(1, Math.min(TILE_GRID_MAX_DIM, Math.round(raw?.rows ?? DEFAULT_TILE_GRID.rows)));
  const gapMm = Math.max(0, Math.min(30, Number.isFinite(raw?.gapMm) ? Number(raw!.gapMm) : DEFAULT_TILE_GRID.gapMm));
  const activeCol = Math.max(0, Math.min(cols - 1, Math.round(raw?.activeCol ?? Math.floor(cols / 2))));
  const activeRow = Math.max(0, Math.min(rows - 1, Math.round(raw?.activeRow ?? Math.floor(rows / 2))));
  const registrationMarks: TileRegistrationPlacement =
    raw?.registrationMarks === "outerRim" || raw?.registrationMarks === "none"
      ? raw.registrationMarks
      : "innerRing";
  const spotlightDistanceMm = Math.max(
    400,
    Math.min(6000, Number.isFinite(raw?.spotlightDistanceMm) ? Number(raw!.spotlightDistanceMm) : 1800),
  );
  const spotlightElevationMm = Math.max(
    0,
    Math.min(4000, Number.isFinite(raw?.spotlightElevationMm) ? Number(raw!.spotlightElevationMm) : 1200),
  );
  return {
    enabled: Boolean(raw?.enabled),
    cols,
    rows,
    gapMm,
    activeCol,
    activeRow,
    registrationMarks,
    spotlightConvergence: raw?.spotlightConvergence ?? true,
    spotlightDistanceMm,
    spotlightElevationMm,
    tileStatus: raw?.tileStatus && typeof raw.tileStatus === "object" ? { ...raw.tileStatus } : {},
  };
}

export function isTileWallActive(grid?: TileGridConfig | null): grid is TileGridConfig {
  return Boolean(grid && grid.enabled && (grid.cols > 1 || grid.rows > 1));
}

/** Match the immutable project revision submitted to the drive, even after a background burn. */
export function completedTileUpdate(
  submitted: StudioDocument,
  drive: Pick<OpticalDrive, "isVirtual"> | undefined,
  stage: BurnProgress["stage"],
  calibrationClusters?: number,
) {
  const grid = submitted.tileGrid;
  if (stage !== "completed" || drive?.isVirtual !== false || calibrationClusters !== undefined ||
      !isTileWallActive(grid)) return null;
  const label = tileLabel(grid.activeCol, grid.activeRow);
  const written: StudioDocument = {
    ...submitted,
    tileGrid: { ...grid, tileStatus: { ...grid.tileStatus, [label]: "burned" } },
  };
  return {
    written,
    apply(current: StudioDocument): StudioDocument {
      if (current === submitted) return written;
      const selected = current.tileGrid;
      if (!selected || selected.tileStatus[label] !== grid.tileStatus[label]) return current;
      // Selecting another tile changes only the grid. Document history keeps the
      // immutable artwork references, including the layers, until an edit or open.
      const keys = new Set([...Object.keys(submitted), ...Object.keys(current)] as (keyof StudioDocument)[]);
      for (const key of keys) {
        if (key !== "tileGrid" && current[key] !== submitted[key]) return current;
      }
      for (const key of Object.keys(grid) as (keyof TileGridConfig)[]) {
        if (key !== "tileStatus" && key !== "activeCol" && key !== "activeRow" && grid[key] !== selected[key]) {
          return current;
        }
      }
      return {
        ...current,
        tileGrid: { ...selected, tileStatus: { ...selected.tileStatus, [label]: "burned" } },
      };
    },
  };
}

/** Row letter A..L + 1-based column number 1..12 (e.g., A1 = top-left, L12 = bottom-right). */
export function tileLabel(col: number, row: number): string {
  const r = Math.max(0, Math.min(25, Math.floor(row)));
  const c = Math.max(0, Math.floor(col));
  return `${String.fromCharCode(65 + r)}${c + 1}`;
}

export function computeTileWallMetrics(grid: TileGridConfig): TileWallMetrics {
  const cols = Math.max(1, Math.min(TILE_GRID_MAX_DIM, Math.round(grid.cols)));
  const rows = Math.max(1, Math.min(TILE_GRID_MAX_DIM, Math.round(grid.rows)));
  const gapMm = Math.max(0, Math.min(30, grid.gapMm));
  const pitchMm = DISC_OUTER_DIAMETER_MM + gapMm;
  const wallWidthMm = (cols - 1) * pitchMm + DISC_OUTER_DIAMETER_MM;
  const wallHeightMm = (rows - 1) * pitchMm + DISC_OUTER_DIAMETER_MM;
  // Fit the circular design cleanly inside the framed wall without cropping edges.
  const wallScale = Math.min(wallWidthMm, wallHeightMm) / DISC_OUTER_DIAMETER_MM;
  return {
    cols,
    rows,
    gapMm,
    pitchMm,
    wallWidthMm,
    wallHeightMm,
    wallScale,
    totalTiles: cols * rows,
  };
}

/** Physical center (mm) of tile (col, row) relative to wall center (+X right, +Y up). */
export function tileCenterWallMm(
  grid: TileGridConfig,
  col: number,
  row: number,
): { cx: number; cy: number } {
  const m = computeTileWallMetrics(grid);
  const cx = (col - (m.cols - 1) * 0.5) * m.pitchMm;
  const cy = ((m.rows - 1) * 0.5 - row) * m.pitchMm;
  return { cx, cy };
}

/**
 * Compute effective light azimuth and elevation for a specific wall tile when Spotlight Convergence
 * is enabled (single gallery spotlight at `(0, spotlightElevationMm, spotlightDistanceMm)`).
 */
export function tileEffectiveLight(
  grid: TileGridConfig,
  col: number,
  row: number,
  baseAzimuthDeg: number,
  baseElevationDeg: number,
): { lightAzimuthDeg: number; lightElevationDeg: number } {
  if (!isTileWallActive(grid) || !grid.spotlightConvergence) {
    return { lightAzimuthDeg: baseAzimuthDeg, lightElevationDeg: baseElevationDeg };
  }
  const { cx, cy } = tileCenterWallMm(grid, col, row);
  const dx = -cx;
  const dy = grid.spotlightElevationMm - cy;
  const dz = Math.max(300, grid.spotlightDistanceMm);
  const planar = Math.hypot(dx, dy);
  let azDeg = (Math.atan2(dy, dx) * 180) / Math.PI;
  if (azDeg < 0) azDeg += 360;
  const elDeg = Math.max(15, Math.min(75, (Math.atan2(dz, Math.max(1e-3, planar)) * 180) / Math.PI));
  return { lightAzimuthDeg: azDeg, lightElevationDeg: elDeg };
}

/**
 * Transform placed single-disc 3D meshes into tile `(col, row)`'s local `[-60, +60] mm` coordinates.
 * Scales X and Y laterally by `wallScale`, preserves physical Z-depth (staying inside the white-LED
 * sharpness envelope), shifts by `-tileCenter`, and fast-culls triangles outside the tile's padded
 * `[-74, +74] mm` stereo parallax window.
 */
export function slicePlacedMeshesForTile(
  placed: PlacedMeshMm[],
  grid: TileGridConfig,
  col: number,
  row: number,
): PlacedMeshMm[] {
  const metrics = computeTileWallMetrics(grid);
  const { cx, cy } = tileCenterWallMm(grid, col, row);
  const scale = metrics.wallScale;
  const clipBound = 74.0; // 60 mm disc + 14 mm stereo Z-shift margin
  const out: PlacedMeshMm[] = [];

  for (const mesh of placed) {
    const srcPos = mesh.triPositions;
    const srcNrm = mesh.triNormals;
    const triCount = mesh.triCount;
    const keepPos: number[] = [];
    const keepNrm: number[] = [];

    for (let t = 0; t < triCount; t++) {
      const b = t * 9;
      const x0 = srcPos[b] * scale - cx;
      const y0 = srcPos[b + 1] * scale - cy;
      const x1 = srcPos[b + 3] * scale - cx;
      const y1 = srcPos[b + 4] * scale - cy;
      const x2 = srcPos[b + 6] * scale - cx;
      const y2 = srcPos[b + 7] * scale - cy;

      const minX = Math.min(x0, x1, x2);
      const maxX = Math.max(x0, x1, x2);
      if (maxX < -clipBound || minX > clipBound) continue;
      const minY = Math.min(y0, y1, y2);
      const maxY = Math.max(y0, y1, y2);
      if (maxY < -clipBound || minY > clipBound) continue;

      keepPos.push(x0, y0, srcPos[b + 2], x1, y1, srcPos[b + 5], x2, y2, srcPos[b + 8]);
      keepNrm.push(
        srcNrm[b],
        srcNrm[b + 1],
        srcNrm[b + 2],
        srcNrm[b + 3],
        srcNrm[b + 4],
        srcNrm[b + 5],
        srcNrm[b + 6],
        srcNrm[b + 7],
        srcNrm[b + 8],
      );
    }

    if (keepPos.length > 0) {
      out.push({
        ...mesh,
        triPositions: Float32Array.from(keepPos),
        triNormals: Float32Array.from(keepNrm),
        triCount: Math.floor(keepPos.length / 9),
      });
    }
  }

  return out;
}

// ---------------------------------------------------------------------------
// Crisp Vector Stroke Font (0..9, A..Z) for 12:00 Registration Marks
// ---------------------------------------------------------------------------

// Normalized strokes in [0..1] × [0..1] (x left->right, y bottom->top)
const VECTOR_GLYPHS: Record<string, Array<[number, number, number, number]>> = {
  "0": [[0, 0, 1, 0], [1, 0, 1, 1], [1, 1, 0, 1], [0, 1, 0, 0]],
  "1": [[0.5, 0, 0.5, 1], [0.2, 0.8, 0.5, 1], [0.2, 0, 0.8, 0]],
  "2": [[0, 1, 1, 1], [1, 1, 1, 0.5], [1, 0.5, 0, 0.5], [0, 0.5, 0, 0], [0, 0, 1, 0]],
  "3": [[0, 1, 1, 1], [1, 1, 1, 0], [0, 0, 1, 0], [0.2, 0.5, 1, 0.5]],
  "4": [[0, 1, 0, 0.45], [0, 0.45, 1, 0.45], [0.85, 1, 0.85, 0]],
  "5": [[1, 1, 0, 1], [0, 1, 0, 0.5], [0, 0.5, 1, 0.5], [1, 0.5, 1, 0], [1, 0, 0, 0]],
  "6": [[1, 1, 0, 1], [0, 1, 0, 0], [0, 0, 1, 0], [1, 0, 1, 0.5], [1, 0.5, 0, 0.5]],
  "7": [[0, 1, 1, 1], [1, 1, 0.35, 0]],
  "8": [[0, 0, 1, 0], [1, 0, 1, 1], [1, 1, 0, 1], [0, 1, 0, 0], [0, 0.5, 1, 0.5]],
  "9": [[1, 0, 1, 1], [1, 1, 0, 1], [0, 1, 0, 0.5], [0, 0.5, 1, 0.5]],
  A: [[0, 0, 0.5, 1], [0.5, 1, 1, 0], [0.2, 0.38, 0.8, 0.38]],
  B: [[0, 0, 0, 1], [0, 1, 0.8, 1], [0.8, 1, 1, 0.78], [1, 0.78, 0.8, 0.52], [0, 0.52, 0.85, 0.52], [0.85, 0.52, 1, 0.25], [1, 0.25, 0.8, 0], [0.8, 0, 0, 0]],
  C: [[1, 1, 0, 1], [0, 1, 0, 0], [0, 0, 1, 0]],
  D: [[0, 0, 0, 1], [0, 1, 0.7, 1], [0.7, 1, 1, 0.7], [1, 0.7, 1, 0.3], [1, 0.3, 0.7, 0], [0.7, 0, 0, 0]],
  E: [[1, 1, 0, 1], [0, 1, 0, 0], [0, 0, 1, 0], [0, 0.5, 0.75, 0.5]],
  F: [[1, 1, 0, 1], [0, 1, 0, 0], [0, 0.5, 0.75, 0.5]],
  G: [[1, 1, 0, 1], [0, 1, 0, 0], [0, 0, 1, 0], [1, 0, 1, 0.5], [1, 0.5, 0.5, 0.5]],
  H: [[0, 0, 0, 1], [1, 0, 1, 1], [0, 0.5, 1, 0.5]],
  I: [[0.2, 1, 0.8, 1], [0.5, 1, 0.5, 0], [0.2, 0, 0.8, 0]],
  J: [[0.2, 1, 1, 1], [0.75, 1, 0.75, 0.15], [0.75, 0.15, 0.4, 0], [0.4, 0, 0, 0.2]],
  K: [[0, 0, 0, 1], [1, 1, 0, 0.45], [0.25, 0.55, 1, 0]],
  L: [[0, 1, 0, 0], [0, 0, 1, 0]],
};

/**
 * Build a flat `z = 0.0 mm` (zero stereo blur) 12:00 orientation tick + coordinate label (`A1`..`L12`)
 * mesh placed subtly on the inner hub margin (`r ≈ 25.0 mm`) or outer rim (`r ≈ 56.8 mm`).
 */
export function buildTileRegistrationMesh(
  label: string,
  placement: TileRegistrationPlacement,
): PlacedMeshMm | null {
  if (placement === "none") return null;
  const clean = label.toUpperCase().trim();
  if (!clean) return null;

  const isInner = placement === "innerRing";
  const baseY = isInner ? 25.15 : 56.45;
  const charH = isInner ? 1.55 : 1.35;
  const charW = charH * 0.68;
  const gap = charH * 0.28;
  const strokeHalfW = isInner ? 0.14 : 0.13;

  const pos: number[] = [];
  const nrm: number[] = [];

  const pushQuad = (x0: number, y0: number, x1: number, y1: number, hw: number) => {
    const dx = x1 - x0;
    const dy = y1 - y0;
    const len = Math.hypot(dx, dy);
    if (len < 1e-5) return;
    const px = (-dy / len) * hw;
    const py = (dx / len) * hw;
    const ax = x0 + px, ay = y0 + py;
    const bx = x0 - px, by = y0 - py;
    const cx = x1 - px, cy = y1 - py;
    const ex = x1 + px, ey = y1 + py;
    // Two CCW triangles at z = 0.00 mm facing +Z
    pos.push(ax, ay, 0, bx, by, 0, cx, cy, 0, ax, ay, 0, cx, cy, 0, ex, ey, 0);
    for (let k = 0; k < 6; k++) nrm.push(0, 0, 1);
  };

  // 12:00 vertical orientation hairline tick directly above/below the label
  const tickY0 = isInner ? 24.15 : 57.15;
  const tickY1 = isInner ? 24.85 : 57.85;
  pushQuad(0, tickY0, 0, tickY1, 0.16);

  const totalW = clean.length * charW + Math.max(0, clean.length - 1) * gap;
  let curX = -totalW * 0.5;
  for (let i = 0; i < clean.length; i++) {
    const segs = VECTOR_GLYPHS[clean[i]];
    if (segs) {
      for (const [sx0, sy0, sx1, sy1] of segs) {
        pushQuad(
          curX + sx0 * charW,
          baseY + sy0 * charH,
          curX + sx1 * charW,
          baseY + sy1 * charH,
          strokeHalfW,
        );
      }
    }
    curX += charW + gap;
  }

  if (pos.length === 0) return null;
  return {
    triPositions: Float32Array.from(pos),
    triNormals: Float32Array.from(nrm),
    triCount: Math.floor(pos.length / 9),
    tintCode: 0, // neutral crisp silver
    isText: true,
    stereoViewMask: 0xff,
  };
}

/**
 * Fast per-tile content occupancy analysis across all `cols × rows` discs (up to 144 tiles in < 2 ms).
 * Uses a single wall-space bounding/occupancy raster so empty corner tiles can be automatically
 * flagged and skipped during batch burning.
 */
export function analyzeTileWallCoverage(
  placedMeshes: PlacedMeshMm[],
  has2DLayers: boolean,
  grid: TileGridConfig,
): TileInfo[] {
  const m = computeTileWallMetrics(grid);
  const scale = m.wallScale;
  const halfW = m.wallWidthMm * 0.5;
  const halfH = m.wallHeightMm * 0.5;

  // Coarse wall occupancy bitmap (192 × 192) built in < 1 ms from triangle vertices + centroids
  const occRes = 192;
  const occ = new Uint8Array(occRes * occRes);
  const toOx = (wx: number) => Math.max(0, Math.min(occRes - 1, Math.floor(((wx + halfW) / m.wallWidthMm) * occRes)));
  const toOy = (wy: number) => Math.max(0, Math.min(occRes - 1, Math.floor(((halfH - wy) / m.wallHeightMm) * occRes)));

  for (const mesh of placedMeshes) {
    const p = mesh.triPositions;
    const tris = mesh.triCount;
    for (let t = 0; t < tris; t++) {
      const b = t * 9;
      const x0 = p[b] * scale, y0 = p[b + 1] * scale;
      const x1 = p[b + 3] * scale, y1 = p[b + 4] * scale;
      const x2 = p[b + 6] * scale, y2 = p[b + 7] * scale;
      const minX = toOx(Math.min(x0, x1, x2));
      const maxX = toOx(Math.max(x0, x1, x2));
      const minY = toOy(Math.max(y0, y1, y2));
      const maxY = toOy(Math.min(y0, y1, y2));
      for (let oy = minY; oy <= maxY; oy++) {
        const rowOff = oy * occRes;
        for (let ox = minX; ox <= maxX; ox++) {
          occ[rowOff + ox] = 1;
        }
      }
    }
  }

  const infos: TileInfo[] = [];
  for (let row = 0; row < m.rows; row++) {
    for (let col = 0; col < m.cols; col++) {
      const lbl = tileLabel(col, row);
      const { cx, cy } = tileCenterWallMm(grid, col, row);
      let hasContent = has2DLayers;

      if (!hasContent) {
        // Check if any occupied cell falls inside this disc's burnable annulus [24, 58] mm
        const xMin = toOx(cx - 58.5);
        const xMax = toOx(cx + 58.5);
        const yMin = toOy(cy + 58.5);
        const yMax = toOy(cy - 58.5);
        outer: for (let oy = yMin; oy <= yMax; oy++) {
          const wy = halfH - ((oy + 0.5) / occRes) * m.wallHeightMm;
          const dy = wy - cy;
          const rowOff = oy * occRes;
          for (let ox = xMin; ox <= xMax; ox++) {
            if (!occ[rowOff + ox]) continue;
            const wx = ((ox + 0.5) / occRes) * m.wallWidthMm - halfW;
            const r = Math.hypot(wx - cx, dy);
            if (r >= 23.0 && r <= 59.0) {
              hasContent = true;
              break outer;
            }
          }
        }
      }

      const saved = grid.tileStatus[lbl];
      const status: TileInfo["status"] =
        saved === "burned"
          ? "burned"
          : saved === "skipped"
            ? "skipped"
            : hasContent
              ? "pending"
              : "empty";

      infos.push({ col, row, label: lbl, centerXMm: cx, centerYMm: cy, hasContent, status });
    }
  }

  return infos;
}

/** Find the next unburned non-empty tile in row-major order after `(fromCol, fromRow)`. */
export function findNextPendingTile(
  tiles: TileInfo[],
  fromCol: number,
  fromRow: number,
  cols: number,
): TileInfo | null {
  if (tiles.length === 0) return null;
  const startIdx = Math.max(0, fromRow * cols + fromCol);
  for (let offset = 1; offset <= tiles.length; offset++) {
    const t = tiles[(startIdx + offset) % tiles.length];
    if (t.status === "pending") return t;
  }
  return null;
}

/**
 * Render a print-ready Gallery Assembly & Mounting Map PNG (`data:image/png;base64,...`)
 * showing exact physical frame dimensions (mm/cm/in), center-to-center drill pitch,
 * `A1..L12` coordinates, burned/pending/blank states, and spotlight placement notes.
 */
export function renderTileWallAssemblyMapDataUrl(
  title: string,
  grid: TileGridConfig,
  tiles: TileInfo[],
): string | null {
  if (typeof document === "undefined") return null;
  const m = computeTileWallMetrics(grid);
  const W = 1600;
  const H = 1760;
  const canvas = document.createElement("canvas");
  canvas.width = W;
  canvas.height = H;
  const ctx = canvas.getContext("2d");
  if (!ctx) return null;

  ctx.fillStyle = "#08090e";
  ctx.fillRect(0, 0, W, H);

  // Header
  ctx.fillStyle = "#f4f6fb";
  ctx.font = "700 34px Inter, Segoe UI, system-ui, sans-serif";
  ctx.textAlign = "left";
  ctx.fillText(`${title || "HoloDisc"} — ${m.cols}×${m.rows} Hologram Wall Assembly Map`, 64, 78);

  const wCm = (m.wallWidthMm / 10).toFixed(1);
  const hCm = (m.wallHeightMm / 10).toFixed(1);
  const wIn = (m.wallWidthMm / 25.4).toFixed(1);
  const hIn = (m.wallHeightMm / 25.4).toFixed(1);
  const activeCount = tiles.filter((t) => t.hasContent).length;
  const burnedCount = tiles.filter((t) => t.status === "burned").length;

  ctx.fillStyle = "#9aa4b8";
  ctx.font = "500 20px Inter, Segoe UI, system-ui, sans-serif";
  ctx.fillText(
    `Frame opening: ${m.wallWidthMm.toFixed(0)} × ${m.wallHeightMm.toFixed(0)} mm (${wCm} × ${hCm} cm / ${wIn} × ${hIn} in)  ·  Center pitch: ${m.pitchMm.toFixed(1)} mm (${m.gapMm} mm gap)  ·  ${activeCount} active / ${m.totalTiles} total (${burnedCount} burned)`,
    64,
    116,
  );

  // Wall framing region
  const padX = 96;
  const topY = 170;
  const availW = W - padX * 2;
  const availH = 1380;
  const pxPerMm = Math.min(availW / m.wallWidthMm, availH / m.wallHeightMm);
  const frameW = m.wallWidthMm * pxPerMm;
  const frameH = m.wallHeightMm * pxPerMm;
  const originX = (W - frameW) * 0.5;
  const originY = topY + (availH - frameH) * 0.5;

  // Outer frame border
  ctx.strokeStyle = "rgba(148, 163, 184, 0.35)";
  ctx.lineWidth = 2;
  ctx.strokeRect(originX - 10, originY - 10, frameW + 20, frameH + 20);

  const discR = 60 * pxPerMm;
  const hubR = 23 * pxPerMm;
  const centerX0 = originX + frameW * 0.5;
  const centerY0 = originY + frameH * 0.5;

  for (const t of tiles) {
    const x = centerX0 + t.centerXMm * pxPerMm;
    const y = centerY0 - t.centerYMm * pxPerMm;

    // Disc body fill by status
    ctx.beginPath();
    ctx.arc(x, y, discR, 0, Math.PI * 2);
    if (t.status === "burned") {
      ctx.fillStyle = "rgba(34, 197, 94, 0.24)";
      ctx.strokeStyle = "#4ade80";
    } else if (t.status === "pending") {
      ctx.fillStyle = "rgba(56, 189, 248, 0.16)";
      ctx.strokeStyle = "#38bdf8";
    } else {
      ctx.fillStyle = "rgba(100, 116, 139, 0.08)";
      ctx.strokeStyle = "rgba(148, 163, 184, 0.28)";
    }
    ctx.lineWidth = Math.max(1.2, discR * 0.03);
    ctx.fill();
    ctx.stroke();

    // Clear hub circle
    ctx.beginPath();
    ctx.arc(x, y, hubR, 0, Math.PI * 2);
    ctx.fillStyle = "#08090e";
    ctx.fill();
    ctx.strokeStyle = "rgba(148, 163, 184, 0.32)";
    ctx.lineWidth = 1;
    ctx.stroke();

    // 12:00 alignment tick
    ctx.beginPath();
    ctx.moveTo(x, y - discR * 0.94);
    ctx.lineTo(x, y - discR * 0.72);
    ctx.strokeStyle = t.hasContent ? "#f8fafc" : "rgba(148, 163, 184, 0.45)";
    ctx.lineWidth = Math.max(1.2, discR * 0.04);
    ctx.stroke();

    // Label
    const fontSize = Math.max(10, Math.min(26, Math.round(discR * 0.42)));
    ctx.font = `700 ${fontSize}px Inter, Segoe UI, system-ui, sans-serif`;
    ctx.fillStyle = t.hasContent ? "#f8fafc" : "#64748b";
    ctx.textAlign = "center";
    ctx.textBaseline = "middle";
    ctx.fillText(t.label, x, y);
  }

  // Footer instructions
  ctx.textAlign = "left";
  ctx.textBaseline = "alphabetic";
  ctx.fillStyle = "#cbd5e1";
  ctx.font = "600 18px Inter, Segoe UI, system-ui, sans-serif";
  const regNote =
    grid.registrationMarks === "none"
      ? "Registration marks disabled."
      : `Align each disc's etched 12:00 tick & code (${grid.registrationMarks === "innerRing" ? "inner hub ring" : "outer rim"}) upright at 12 o'clock.`;
  ctx.fillText(`Mounting: ${regNote}`, 64, H - 96);

  const spotNote = grid.spotlightConvergence
    ? `Gallery Spotlight Convergence active: mount a single warm/neutral point LED ${(grid.spotlightDistanceMm / 1000).toFixed(2)} m in front and ${(grid.spotlightElevationMm / 1000).toFixed(2)} m above wall center.`
    : "Uniform parallel lighting: illuminate with an overhead point LED ~35°–45° off axis.";
  ctx.fillStyle = "#94a3b8";
  ctx.font = "500 17px Inter, Segoe UI, system-ui, sans-serif";
  ctx.fillText(spotNote, 64, H - 60);

  return canvas.toDataURL("image/png");
}
