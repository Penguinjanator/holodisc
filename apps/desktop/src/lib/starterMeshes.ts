/**
 * Bundled HDM1 sculpted 3D starter mesh decoder for HoloDisc Desktop (Windows & Linux).
 * Decodes the exact same Apache-2.0 HDM1 binary geometry shipped in macOS `HoloDiscCore`.
 */

import type { Mesh } from "@holodisc/optical/multiview";
import {
  SCULPTED_STARTER_MESH_DATA,
  type SculptedStarterMeshId,
} from "./starterMeshData";

export type { SculptedStarterMeshId };

export type SculptedMesh = Mesh & {
  normals: Float32Array;
};

const DECODED_CACHE = new Map<SculptedStarterMeshId, SculptedMesh>();

function decodeBase64ToBytes(b64: string): Uint8Array {
  const native = Uint8Array as typeof Uint8Array & { fromBase64?: (s: string) => Uint8Array };
  if (native.fromBase64) return native.fromBase64(b64);
  if (typeof Buffer !== "undefined") return Buffer.from(b64, "base64");
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

/** Decode a HoloDisc `HDM1` binary mesh matching `ProjectStore.swift:311-375`. */
export function decodeHdm1Mesh(bytes: Uint8Array, name: string): SculptedMesh {
  return parseMesh(bytes, name, false);
}

const littleEndian = new Uint8Array(new Uint16Array([1]).buffer)[0] === 1;

function parseMesh(bytes: Uint8Array, name: string, owned: boolean): SculptedMesh {
  if (
    bytes.byteLength < 12 ||
    bytes[0] !== 0x48 ||
    bytes[1] !== 0x44 ||
    bytes[2] !== 0x4d ||
    bytes[3] !== 0x31
  ) {
    throw new Error(`Invalid HDM1 header for ${name}`);
  }
  const dv = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const vertexCount = dv.getUint32(4, true);
  const indexCount = dv.getUint32(8, true);
  const expected = 12 + vertexCount * 24 + indexCount * 4;
  if (bytes.byteLength !== expected) {
    throw new Error(
      `Invalid HDM1 byte length for ${name}: expected ${expected}, got ${bytes.byteLength}`,
    );
  }

  // Only a freshly decoded, privately owned payload may back the cached arrays.
  // Public callers can mutate or release their input immediately after decoding.
  if (owned && littleEndian && bytes.byteOffset % 4 === 0) {
    const start = bytes.byteOffset + 12;
    const stride = vertexCount * 12;
    return {
      name,
      positions: new Float32Array(bytes.buffer, start, vertexCount * 3),
      normals: new Float32Array(bytes.buffer, start + stride, vertexCount * 3),
      indices: new Uint32Array(bytes.buffer, start + 2 * stride, indexCount),
    };
  }
  const positions = new Float32Array(vertexCount * 3);
  const normals = new Float32Array(vertexCount * 3);
  const indices = new Uint32Array(indexCount);

  let off = 12;
  for (let i = 0; i < vertexCount * 3; i++) {
    positions[i] = dv.getFloat32(off, true);
    off += 4;
  }
  for (let i = 0; i < vertexCount * 3; i++) {
    normals[i] = dv.getFloat32(off, true);
    off += 4;
  }
  for (let i = 0; i < indexCount; i++) {
    indices[i] = dv.getUint32(off, true);
    off += 4;
  }

  return { name, positions, normals, indices };
}

/** Lazily decode and cache one of the bundled high-res sculpted or sacred-geometry HDM1 meshes. */
export function getSculptedStarterMesh(id: SculptedStarterMeshId): SculptedMesh {
  const cached = DECODED_CACHE.get(id);
  if (cached) return cached;
  const entry = SCULPTED_STARTER_MESH_DATA[id];
  const bytes = decodeBase64ToBytes(entry.hdm1Base64);
  const mesh = parseMesh(bytes, entry.name, true);
  DECODED_CACHE.set(id, mesh);
  return mesh;
}
