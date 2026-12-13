/**
 * Finite-pupil-plane target geometry, following section 12 of
 * https://cartelet0423.github.io/BD_Full_Parallax/ . Coordinates are mm,
 * positive Z toward the viewer. This path never selects the burn codebook.
 */
export const eyeDistance = 530;
export const halfField = 8;

export function projectCoordinate(position: number, z: number, angleDeg: number) {
  return (position - z * Math.tan((angleDeg * Math.PI) / 180)) / (1 - z / eyeDistance);
}

export interface TriangleSoup {
  triPositions: Float32Array;
}

// One pixel at a specified physical point can also be used as a light-field target.
export function targetView(
  meshes: readonly TriangleSoup[],
  horizontal: number,
  vertical: number,
  size: number,
  centerX = 0,
  centerY = 0,
) {
  if (
    !Number.isInteger(size) ||
    size < 1 ||
    size > 2048 ||
    ![horizontal, vertical, centerX, centerY].every(Number.isFinite) ||
    Math.max(Math.abs(horizontal), Math.abs(vertical)) > halfField
  )
    throw new RangeError("Invalid pupil or raster");
  const luminance = new Uint8Array(size * size);
  const depth = new Float32Array(size * size);
  const scale = size / 120,
    mid = (size - 1) / 2;
  const tx = Math.tan((horizontal * Math.PI) / 180),
    ty = Math.tan((vertical * Math.PI) / 180);
  const x = new Float64Array(3),
    y = new Float64Array(3),
    w = new Float64Array(3);
  for (const { triPositions: p } of meshes) {
    triangles: for (let i = 0; i + 8 < p.length; i += 9) {
      for (let k = 0; k < 3; k++) {
        const j = i + k * 3,
          z = p[j + 2];
        if (z >= eyeDistance || !Number.isFinite(z)) continue triangles;
        w[k] = 1 / (1 - z / eyeDistance);
        x[k] = mid + ((p[j] - z * tx) * w[k] - centerX) * scale;
        y[k] = mid - ((p[j + 1] - z * ty) * w[k] - centerY) * scale;
      }
      const left = Math.max(0, Math.ceil(Math.min(x[0], x[1], x[2])));
      const right = Math.min(size - 1, Math.floor(Math.max(x[0], x[1], x[2])));
      const top = Math.max(0, Math.ceil(Math.min(y[0], y[1], y[2])));
      const bottom = Math.min(size - 1, Math.floor(Math.max(y[0], y[1], y[2])));
      if (right < left || bottom < top) continue;
      const ax = x[1] - x[0],
        ay = y[1] - y[0],
        bx = x[2] - x[0],
        by = y[2] - y[0];
      const det = ax * by - ay * bx;
      if (Math.abs(det) < 1e-12) continue;
      const a = p[i + 3] - p[i],
        b = p[i + 4] - p[i + 1],
        c = p[i + 5] - p[i + 2];
      const d = p[i + 6] - p[i],
        e = p[i + 7] - p[i + 1],
        f = p[i + 8] - p[i + 2];
      const nx = b * f - c * e,
        ny = c * d - a * f,
        nz = a * e - b * d;
      // Fixed diffuse lighting isolates motion from moving highlights.
      const light = Math.abs(-0.36 * nx + 0.48 * ny + 0.8 * nz) / Math.hypot(nx, ny, nz);
      for (let row = top; row <= bottom; row++)
        for (let col = left; col <= right; col++) {
          const dx = col - x[0],
            dy = row - y[0];
          const u = (dx * by - dy * bx) / det,
            v = (ax * dy - ay * dx) / det;
          if (u < -1e-7 || v < -1e-7 || u + v > 1.0000001) continue;
          const r2 = ((col - mid) / scale + centerX) ** 2 + ((mid - row) / scale + centerY) ** 2;
          if (r2 < 24 * 24 || r2 > 58 * 58) continue;
          const j = row * size + col;
          const inv = (1 - u - v) * w[0] + u * w[1] + v * w[2];
          if (inv > depth[j]) {
            depth[j] = inv;
            luminance[j] = Math.round(35 + 215 * light);
          }
        }
    }
  }
  return luminance;
}
