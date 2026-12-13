import { expect, test } from "vitest";
import { MACOS_STARTER_TEMPLATES, createDocumentFromMacosTemplate } from "./starterTemplates";
import { STARTER_CATALOG } from "./starterCatalog";
import { SCULPTED_STARTER_MESH_DATA, type SculptedStarterMeshId } from "./starterMeshData";
import { decodeHdm1Mesh, getSculptedStarterMesh } from "./starterMeshes";

test("all cached starter geometry matches the independent little-endian decoder", () => {
  const ids = Object.keys(SCULPTED_STARTER_MESH_DATA) as SculptedStarterMeshId[];
  const start = performance.now();
  const meshes = ids.map(getSculptedStarterMesh);
  if (process.env.BENCH_STARTERS) console.log("Starter meshes", ids.length, performance.now() - start, "ms");
  for (const [i, id] of ids.entries()) {
    const item = SCULPTED_STARTER_MESH_DATA[id];
    const bytes = Buffer.from(item.hdm1Base64, "base64");
    const reference = decodeHdm1Mesh(bytes, item.name);
    bytes.fill(0);
    const cached = meshes[i];
    expect(getSculptedStarterMesh(id)).toBe(cached);
    for (const key of ["positions", "normals", "indices"] as const) {
      const field = cached[key], original = reference[key];
      expect(Buffer.from(field.buffer, field.byteOffset, field.byteLength)
        .equals(Buffer.from(original.buffer, original.byteOffset, original.byteLength))).toBe(true);
    }
  }
});

test("the lazy library preserves synchronous template selection and fresh layer identities", async () => {
  const library = await import("./starterTemplates");
  expect(library.MACOS_STARTER_TEMPLATES).toBe(MACOS_STARTER_TEMPLATES);
  expect(MACOS_STARTER_TEMPLATES.map(t => t.id)).toEqual(STARTER_CATALOG.map(t => t.id));
  for (const template of MACOS_STARTER_TEMPLATES) {
    const preview = template.createDocument();
    const selected = createDocumentFromMacosTemplate(template.id);
    expect(preview.layers.length).toBeGreaterThan(0);
    expect(selected.layers[0].id).not.toEqual(preview.layers[0].id);
    expect(selected.layers.map(l => l.name)).toEqual(preview.layers.map(l => l.name));
  }
});
