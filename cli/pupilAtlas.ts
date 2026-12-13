import { eyeDistance, targetView } from "../core/optical/fullParallax";
import { CHANNEL_BIT_LENGTH_MM, INNER_RADIUS_MM, OUTER_RADIUS_MM, TRACK_PITCH_MM } from "../core/optical/params";

// The 120 mm targetView raster has exactly 625 cells of 192 μm per side.
// World +Y is up. Each cell has seven rows of seven 27.43 μm directional tiles.
const cells = 625,
  side = 7,
  half = 3,
  tiles = side * cells,
  tileMm = 0.192 / side;
const wavelengthMm = 0.000532;
const sourceX = 60;
const eyeOffset = (degrees: number) => eyeDistance * Math.tan((degrees * Math.PI) / 180);
const low = 0x09,
  high = 0x9e;

// A normal byte spans 12T, or 13.5T across a DC-control insertion. This is a
// local sampling guard. BIS, sync and ECC gaps also affect the physical result.
const tangentialLimit = 0.5 / (13.5 * CHANNEL_BIT_LENGTH_MM);
const radialLimit = 0.5 / TRACK_PITCH_MM;

// First-order power of a binary grating scales as sin²(π * duty).
const duty = Float32Array.from({ length: 256 }, (_, value) => Math.asin(Math.sqrt(value / 255)) / Math.PI);

/**
 * Experimental spatial multiplexing for a BD-R target, in disc-plane mm.
 * The point source is at (60, 0, 530) mm. The 49 pupil positions are at
 * horizontal and vertical angles from −3° to +3° in 1° steps from the disc center.
 * The caller maps byte midpoints to disc coordinates and inverts the scrambler.
 * The returned values describe reflectivity targets, not measured reflectivity.
 */
export function makePupilAtlas(triPositions: Float32Array): (xMm: number, yMm: number) => number {
  if (!triPositions.length || triPositions.length % 9 || !triPositions.every(Number.isFinite)) {
    throw new RangeError("Expected finite XYZ triangle coordinates");
  }
  // Store duty, X and Y cycles per tile, and a deterministic phase per tile.
  // Compute one z-buffered view at a time. No disc-sized channel buffer is needed.
  const table = new Float32Array(tiles * tiles * 4);
  let active = 0;
  for (let v = -half; v <= half; v++)
    for (let h = -half; h <= half; h++) {
      const view = targetView([{ triPositions }], h, v, cells);
      for (let j = 0; j < view.length; j++) {
        if (!view[j]) continue;
        const col = side * (j % cells) + half + h;
        const row = side * (cells - 1 - Math.floor(j / cells)) + half + v;
        const x = (col + 0.5 - tiles / 2) * tileMm;
        const y = (row + 0.5 - tiles / 2) * tileMm;

        // Grating vector in the global frame, (unit-to-source + unit-to-eye) / λ.
        // Keep this frame fixed across adjacent tracks, including the azimuth seam.
        const lx = sourceX - x,
          ly = -y;
        const ex = eyeOffset(h) - x,
          ey = eyeOffset(v) - y;
        const ld = Math.hypot(lx, ly, eyeDistance);
        const ed = Math.hypot(ex, ey, eyeDistance);
        const fx = (lx / ld + ex / ed) / wavelengthMm;
        const fy = (ly / ld + ey / ed) / wavelengthMm;
        const r = Math.hypot(x, y);
        const tangential = (x * fy - y * fx) / r;
        const radial = (x * fx + y * fy) / r;
        // Suppress unresolved gratings and tiles with fewer than two cycles
        // (too close to the specular direction to isolate a useful first order).
        if (
          Math.abs(tangential) >= tangentialLimit ||
          Math.abs(radial) >= radialLimit ||
          Math.hypot(fx, fy) * tileMm < 2
        )
          continue;
        const k = row * tiles + col;
        const i = 4 * k;
        table[i] = duty[view[j]];
        table[i + 1] = fx * tileMm;
        table[i + 2] = fy * tileMm;
        // Change phase between tiles only. Never randomize individual tracks.
        table[i + 3] = (Math.imul(k + 1, 0x9e3779b1) >>> 0) / 4294967296;
        active++;
      }
    }
  if (!active) throw new RangeError("No visible, resolvable tiles in the BD-R band");

  return (xMm, yMm) => {
    const r2 = xMm * xMm + yMm * yMm;
    if (!(r2 >= INNER_RADIUS_MM ** 2 && r2 <= OUTER_RADIUS_MM ** 2)) return low;
    const x = xMm / tileMm + tiles / 2,
      y = yMm / tileMm + tiles / 2;
    const col = Math.floor(x),
      row = Math.floor(y);
    const i = (row * tiles + col) * 4;
    if (!table[i]) return low;
    const phase = table[i + 1] * (x - col - 0.5) + table[i + 2] * (y - row - 0.5) + table[i + 3];
    return phase - Math.floor(phase) < table[i] ? high : low;
  };
}
