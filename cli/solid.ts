// Portable authoring input. Output uses the existing native package readers on both platforms.
import { createHash } from "node:crypto";
import { mkdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { join } from "node:path";

type Point = [number, number, number];
type Surface = { positions: ArrayLike<number>; indices: ArrayLike<number> };
type Primitive = "star" | "crystal" | "torus";

function panes(): Surface {
  const positions: number[] = [], indices: number[] = [];
  // Square faces with a circular hub clearance and straight, slightly offset side walls.
  const start = Math.asin(4.5 / 29);
  for (const sx of [-1, 1]) for (const sy of [-1, 1]) {
    const outline = [[38, 38], [4.5, 38]];
    for (let i = 0; i <= 16; i++) {
      const a = Math.PI / 2 - start - i * (Math.PI / 2 - 2 * start) / 16;
      outline.push([29 * Math.cos(a), 29 * Math.sin(a)]);
    }
    outline.push([38, 4.5]);
    if (sx * sy < 0) outline.push(...outline.splice(1).reverse());
    const front = positions.length / 3, n = outline.length, back = front + n;
    for (const side of [1, -1]) for (const [x, y] of outline)
      positions.push(x * sx + side, y * sy + side * 0.8, side * 25);
    for (let i = 1; i < n - 1; i++)
      indices.push(front, front+i, front+i+1, back, back+i+1, back+i);
    for (let i = 0; i < n; i++) {
      const j = (i + 1) % n;
      indices.push(front+i, back+i, back+j, front+i, back+j, front+j);
    }
  }
  return { positions, indices };
}

// Split vertices at the facet boundaries. Sharing normals here rounds a flat logo's edges.
function encode(mesh: Surface): Buffer {
  const count = mesh.indices.length;
  const bytes = Buffer.alloc(12 + count * 28);
  bytes.write("HDM1");
  bytes.writeUInt32LE(count, 4);
  bytes.writeUInt32LE(count, 8);
  const vertex = (i: number): Point => {
    const k = mesh.indices[i] * 3;
    return [mesh.positions[k], mesh.positions[k+1], mesh.positions[k+2]];
  };
  for (let i = 0; i < count; i += 3) {
    const a = vertex(i), b = vertex(i+1), c = vertex(i+2);
    const [x,y,z] = b.map((v,k) => v-a[k]), [u,w,t] = c.map((v,k) => v-a[k]);
    const normal = [y*t-z*w, z*u-x*t, x*w-y*u];
    const length = Math.hypot(...normal);
    if (length < 1e-10) throw new Error("Degenerate triangle");
    for (const [offset, p] of [a,b,c].entries()) {
      const j = i + offset;
      for (let k = 0; k < 3; k++) {
        bytes.writeFloatLE(p[k], 12 + j*12 + k*4);
        bytes.writeFloatLE(normal[k]/length, 12 + (count+j)*12 + k*4);
      }
      bytes.writeUInt32LE(j, 12 + count*24 + j*4);
    }
  }
  return bytes;
}

export function compileSolid(input: unknown, primitive: (id: Primitive) => Surface) {
  if (!input || typeof input !== "object" || Array.isArray(input)) throw new Error("Expected a JSON object");
  const spec = input as Record<string, unknown>;
  for (const key of Object.keys(spec))
    if (!["version","subject","geometry","bevel","parallax","coverage","mesh"].includes(key))
      throw new Error("Unknown field: " + key);
  const { version = 1, subject, geometry = "solid", bevel = 0, parallax = "maximum", coverage = "full", mesh } = spec;
  if (version !== 1 || geometry !== "solid" || bevel !== 0 || coverage !== "full" ||
      (parallax !== "maximum" && parallax !== "balanced"))
    throw new Error("Expected v1 solid geometry, zero bevel, full coverage and maximum or balanced parallax");
  if (typeof subject !== "string" || !subject.trim() || subject.length > 128) throw new Error("Invalid subject");
  const logo = subject === "Windows logo" && mesh === undefined;
  let source: Surface;
  if (mesh !== undefined) {
    if (!mesh || typeof mesh !== "object" || Object.keys(mesh).some(k => !["positions","indices"].includes(k)))
      throw new Error("Invalid mesh");
    const { positions, indices } = mesh as Surface;
    if (!Array.isArray(positions) || positions.length < 12 || positions.length > 300000 || positions.length % 3 ||
        !positions.every(v => Number.isFinite(v) && Math.abs(v) <= 10000) ||
        !Array.isArray(indices) || indices.length < 12 || indices.length > 600000 || indices.length % 3 ||
        !indices.every(v => Number.isInteger(v) && v >= 0 && v < positions.length/3))
      throw new Error("Invalid vertex coordinates or triangle indices");
    if (new Set(indices).size !== positions.length/3) throw new Error("Unreferenced vertices");
    source = { positions, indices };
  } else if (logo) source = panes();
  else if (subject === "star" || subject === "crystal" || subject === "torus") source = primitive(subject);
  else throw new Error("Supply an indexed mesh for this subject");
  const depth = parallax === "maximum" ? 10 : 5;
  let scale = 10;
  if (!logo) {
    // Normalize arbitrary geometry to a 24 mm object centered on the recordable band.
    const lo = [Infinity,Infinity,Infinity], hi = [-Infinity,-Infinity,-Infinity];
    Array.from(source.positions).forEach((v,i) => {
      const k = i%3;
      lo[k] = Math.min(lo[k],v);
      hi[k] = Math.max(hi[k],v);
    });
    const span = hi.map((v,i) => v-lo[i]);
    if (Math.min(...span) < 1e-6) throw new Error("Expected a volumetric mesh");
    const points = Array.from(source.positions, (v,i) => v - (lo[i%3]+hi[i%3])/2);
    let radius = 0;
    for (let i=0; i<points.length; i+=3) radius = Math.max(radius,Math.hypot(points[i],points[i+1]));
    // Unit radius survives Windows OBJ normalization and the native Mac mesh reader.
    for (let i=0; i<points.length; i+=3) {
      points[i] *= 12/radius;
      points[i+1] *= 12/radius;
      points[i+2] *= depth/span[2];
    }
    scale = 0;
    for (let i=0; i<points.length; i+=3) scale = Math.max(scale,Math.hypot(points[i],points[i+1],points[i+2]));
    source = {positions: points.map(v => v/scale), indices: source.indices};
  }
  const bytes = encode(source);
  const key = createHash("sha256").update(bytes).digest("hex");
  const id = [key.slice(0,8),key.slice(8,12),"5"+key.slice(13,16),"a"+key.slice(17,20),key.slice(20,32)].join("-");
  const asset = "assets/"+id+".hdm1";
  const project = {
    schemaVersion: 1, title: subject, discFormat: "bdr25", mediaPreset: "cmcmagBA5",
    renderStyle: "stereoParallax3D", discSpan: "full", lightElevationDeg: 35, lightAzimuthDeg: 225,
    stereoViewPreset: "continuousFullBand8", stereoProjectionMode: { uprightTopArc: {} },
    views: 8, trimUnusedOuterMargin: false, spiralShearTrimDeg: 0,
    layers: [{ id, name: subject, kind: "model3D", isVisible: true, mesh: asset,
      fillMode: logo ? "cover" : "ring", radiusMm: 41, angleDeg: 90, scale, rotationDeg: 0,
      yaw3DDeg: 0, pitch3DDeg: 0, roll3DDeg: 0, curveAroundDisc: false, curveStrength: 0,
      depthScale: logo ? depth/10 : 1, zOffsetMm: 0, carrierPeriodUm: 1.19,
      spectralTint: "neutral", stereoViewMask: 255, symmetryMode: "none", repeatCount: 1,
      symmetrySpacing: 1, coverZoom: logo ? 78/116 : 1, coverOffsetXMm: 0, coverOffsetYMm: 0 }],
  };
  return { project, bytes, asset };
}

export function writeSolid(input: string, output: string, primitive: (id: Primitive) => Surface) {
  if (!output.endsWith(".holodisc") || !input || statSync(input).size > 16*1024*1024)
    throw new Error("Use --input recipe.json (max 16 MiB) --out New.holodisc");
  const { project, bytes, asset } = compileSolid(JSON.parse(readFileSync(input,"utf8")), primitive);
  mkdirSync(output);
  try {
    mkdirSync(join(output, "assets"));
    writeFileSync(join(output, asset), bytes);
    writeFileSync(join(output, "project.json"), JSON.stringify(project,null,2)+"\n");
  } catch (error) {
    rmSync(output, { recursive: true, force: true });
    throw error;
  }
}
