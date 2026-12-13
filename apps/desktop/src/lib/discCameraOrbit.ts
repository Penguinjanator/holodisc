import type { CameraAxisLock, StereoEyePreview } from "./studioTypes";

/**
 * macOS-parity optical bench camera orbit, studio lamp drag, and CSS 3D projection helpers
 * for HoloDisc Desktop (Windows & Linux).
 *
 * Sign conventions match `apps/holodisc/macos/Sources/HoloDiscMac/MetalDiscView.swift`:
 * - Horizontal disc drag (`dx > 0`, mouse right): `cameraYawDeg -= dx * 0.4`
 *   (camera orbits clockwise around the disc so the near 6:00 rim follows the cursor right).
 * - Vertical disc drag (`dy > 0`, mouse down): `cameraPitchDeg += dy * 0.3`
 *   (camera rises toward top-down / overhead; dragging up lowers camera toward oblique edge-on).
 * - Studio lamp drag (`Alt+drag` or middle-drag): `lightAzimuthDeg -= dx * 0.5`,
 *   `lightElevationDeg -= dy * 0.3`.
 */

export const DEFAULT_CAMERA_YAW_DEG = -90;
export const CAMERA_PITCH_MIN_DEG = 24;
export const CAMERA_PITCH_MAX_DEG = 86;
export const CAMERA_YAW_DEG_PER_PX = 0.4;
export const CAMERA_PITCH_DEG_PER_PX = 0.3;

export const LAMP_AZIMUTH_DEG_PER_PX = 0.5;
export const LAMP_ELEVATION_DEG_PER_PX = 0.3;
export const LAMP_ELEVATION_MIN_DEG = 5;
export const LAMP_ELEVATION_MAX_DEG = 85;

/** Matches `.disc-perspective-frame { perspective: 1100px; }`. */
export const DISC_CSS_PERSPECTIVE_PX = 1100;

const DEG = Math.PI / 180;

export function clampCameraPitchDeg(pitchDeg: number): number {
  const safe = Number.isFinite(pitchDeg) ? pitchDeg : CAMERA_PITCH_MAX_DEG;
  return Math.max(CAMERA_PITCH_MIN_DEG, Math.min(CAMERA_PITCH_MAX_DEG, safe));
}

export function wrapDeg360(deg: number): number {
  const m = deg % 360;
  const wrapped = m < 0 ? m + 360 : m;
  return wrapped >= 360 ? 0 : wrapped + 0;
}

export interface CameraOrbitStart {
  cameraYawDeg: number;
  cameraPitchDeg: number;
}

export interface CameraOrbitResult {
  cameraYawDeg: number;
  cameraPitchDeg: number;
}

/**
 * Compute updated camera orbit angles from a pointer drag delta `(dx, dy)` in CSS pixels
 * (`+dx` = right, `+dy` = down), matching macOS `MetalDiscView.swift:196-204`.
 */
export function computeCameraOrbitDrag(
  start: CameraOrbitStart,
  dx: number,
  dy: number,
  axisLock: CameraAxisLock,
): CameraOrbitResult {
  const allowH = axisLock === "free" || axisLock === "horizontalOnly";
  const allowV = axisLock === "free" || axisLock === "verticalOnly";
  const cameraYawDeg = allowH
    ? start.cameraYawDeg - dx * CAMERA_YAW_DEG_PER_PX
    : start.cameraYawDeg;
  const cameraPitchDeg = allowV
    ? clampCameraPitchDeg(start.cameraPitchDeg + dy * CAMERA_PITCH_DEG_PER_PX)
    : clampCameraPitchDeg(start.cameraPitchDeg);
  return { cameraYawDeg, cameraPitchDeg };
}

export interface LampDragStart {
  az: number;
  el: number;
}

export interface LampDragResult {
  az: number;
  el: number;
}

/**
 * Compute updated studio lamp azimuth & elevation from an `Alt+drag` / middle-drag delta `(dx, dy)`
 * (`+dx` = right, `+dy` = down), matching macOS `MetalDiscView.swift:205-209`.
 */
export function computeLampDrag(
  start: LampDragStart,
  dx: number,
  dy: number,
): LampDragResult {
  const az = wrapDeg360(
    Math.round((start.az - dx * LAMP_AZIMUTH_DEG_PER_PX) * 10) / 10,
  );
  const el = Math.max(
    LAMP_ELEVATION_MIN_DEG,
    Math.min(
      LAMP_ELEVATION_MAX_DEG,
      Math.round((start.el - dy * LAMP_ELEVATION_DEG_PER_PX) * 10) / 10,
    ),
  );
  return { az, el };
}

export interface DiscCssAngles {
  zoom: number;
  rotateXDeg: number;
  rotateYDeg: number;
  rotateZDeg: number;
}

export interface DiscViewTransformParams {
  zoom: number;
  cameraPitchDeg: number;
  cameraYawDeg: number;
  tiltDeg: number;
  stereoEye: StereoEyePreview;
}

export function computeDiscCssAngles(
  params: DiscViewTransformParams,
): DiscCssAngles {
  const clampedPitch = clampCameraPitchDeg(params.cameraPitchDeg);
  const rotateXDeg = (CAMERA_PITCH_MAX_DEG - clampedPitch) * 0.58;
  // Same sign as the stereo preview field (macOS convention: left eye views from left, +tilt).
  const eyeYaw =
    params.stereoEye === "left" ? 5 : params.stereoEye === "right" ? -5 : 0;
  const safeTilt = Number.isFinite(params.tiltDeg) ? params.tiltDeg : 0;
  const rotateYDeg = Math.max(-22, Math.min(22, safeTilt * 0.65 + eyeYaw));
  const safeYaw = Number.isFinite(params.cameraYawDeg)
    ? params.cameraYawDeg
    : DEFAULT_CAMERA_YAW_DEG;
  // At default cameraYawDeg = -90°, rotateZDeg = 0°. Dragging right decreases cameraYawDeg,
  // making rotateZDeg negative (counter-clockwise spin on screen) so the near 6:00 rim moves right.
  const rotateZDeg = safeYaw - DEFAULT_CAMERA_YAW_DEG;
  const zoom = Number.isFinite(params.zoom) ? params.zoom : 1;
  return { zoom, rotateXDeg, rotateYDeg, rotateZDeg };
}

export function formatDiscCssTransform(angles: DiscCssAngles): string {
  return `scale(${angles.zoom.toFixed(3)}) rotateX(${angles.rotateXDeg.toFixed(2)}deg) rotateY(${angles.rotateYDeg.toFixed(2)}deg) rotateZ(${angles.rotateZDeg.toFixed(2)}deg)`;
}

/**
 * First two columns of `scale(zoom) * rotateX(rx) * rotateY(ry) * rotateZ(rz)` in CSS 3D
 * (`+X` right, `+Y` down, `+Z` toward viewer), applied right-to-left per W3C CSS Transforms L2.
 */
function discPlaneColumns(angles: DiscCssAngles): {
  ax: number;
  ay: number;
  az: number;
  bx: number;
  by: number;
  bz: number;
} {
  const rx = angles.rotateXDeg * DEG;
  const ry = angles.rotateYDeg * DEG;
  const rz = angles.rotateZDeg * DEG;
  const cx = Math.cos(rx);
  const sx = Math.sin(rx);
  const cy = Math.cos(ry);
  const sy = Math.sin(ry);
  const cz = Math.cos(rz);
  const sz = Math.sin(rz);
  const z = angles.zoom;

  const transformBasis = (x0: number, y0: number) => {
    // 1. rotateZ(rz)
    const x1 = x0 * cz - y0 * sz;
    const y1 = x0 * sz + y0 * cz;
    // 2. rotateY(ry) with z1 = 0
    const x2 = x1 * cy;
    const y2 = y1;
    const z2 = -x1 * sy;
    // 3. rotateX(rx)
    const x3 = x2;
    const y3 = y2 * cx - z2 * sx;
    const z3 = y2 * sx + z2 * cx;
    // 4. scale(zoom)
    // CSS scale(s) scales X and Y only. Perspective still uses the original depth.
    return [x3 * z, y3 * z, z3] as const;
  };

  const [ax, ay, az] = transformBasis(1, 0);
  const [bx, by, bz] = transformBasis(0, 1);
  return { ax, ay, az, bx, by, bz };
}

/**
 * Forward projection of a local canvas offset `(u, v)` (`+u` right, `+v` down, px from centre)
 * through CSS `perspective(perspectivePx)` + `formatDiscCssTransform(angles)`.
 */
export function projectDiscLocalPoint(
  u: number,
  v: number,
  angles: DiscCssAngles,
  perspectivePx = DISC_CSS_PERSPECTIVE_PX,
): { sx: number; sy: number } | null {
  const { ax, ay, az, bx, by, bz } = discPlaneColumns(angles);
  const X = ax * u + bx * v;
  const Y = ay * u + by * v;
  const Z = az * u + bz * v;
  const denom = perspectivePx - Z;
  if (denom <= 1e-3) return null;
  const scale = perspectivePx / denom;
  return { sx: X * scale, sy: Y * scale };
}

/**
 * Exact inverse of `projectDiscLocalPoint`: maps screen offset `(sx, sy)` from the perspective
 * frame centre back to untransformed local canvas offset `(u, v)` (`+u` right, `+v` down).
 */
export function unprojectDiscClientOffset(
  sx: number,
  sy: number,
  angles: DiscCssAngles,
  perspectivePx = DISC_CSS_PERSPECTIVE_PX,
): { u: number; v: number } | null {
  const { ax, ay, az, bx, by, bz } = discPlaneColumns(angles);
  const m00 = perspectivePx * ax + sx * az;
  const m01 = perspectivePx * bx + sx * bz;
  const m10 = perspectivePx * ay + sy * az;
  const m11 = perspectivePx * by + sy * bz;
  const det = m00 * m11 - m01 * m10;
  if (!Number.isFinite(det) || Math.abs(det) < 1e-6) return null;
  const rhs0 = perspectivePx * sx;
  const rhs1 = perspectivePx * sy;
  return {
    u: (rhs0 * m11 - m01 * rhs1) / det,
    v: (m00 * rhs1 - rhs0 * m10) / det,
  };
}
