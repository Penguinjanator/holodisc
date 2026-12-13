import type { compileSolid } from "../cli/solid";

// The compiler emits unshared XYZ triples with consecutive indices.
export function solidTriangles({ project, bytes }: ReturnType<typeof compileSolid>) {
  const layer = project.layers[0],
    count = bytes.readUInt32LE(4);
  const triPositions = Float32Array.from({ length: 3 * count }, (_, i) => bytes.readFloatLE(12 + i * 4));
  let base = Infinity,
    xMin = Infinity,
    xMax = -Infinity,
    yMin = Infinity,
    yMax = -Infinity;
  for (let i = 0; i < triPositions.length; i += 3) {
    xMin = Math.min(xMin, triPositions[i]);
    xMax = Math.max(xMax, triPositions[i]);
    yMin = Math.min(yMin, triPositions[i + 1]);
    yMax = Math.max(yMax, triPositions[i + 1]);
    base = Math.min(base, triPositions[i + 2]);
  }
  const cover = layer.fillMode === "cover";
  const scale = cover ? (116 * layer.coverZoom) / Math.min(xMax - xMin, yMax - yMin) : layer.scale;
  for (let i = 0; i < triPositions.length; i += 3) {
    triPositions[i] *= scale;
    triPositions[i + 1] = triPositions[i + 1] * scale + (cover ? 0 : layer.radiusMm);
    triPositions[i + 2] = (triPositions[i + 2] - base) * scale * (cover ? 0.2 : 1) * layer.depthScale;
  }
  return triPositions;
}
