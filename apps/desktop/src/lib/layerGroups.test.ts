import { expect, test } from "vitest";
import { canGroup, duplicateMembers, groupFields, normalizeGroups, setGroup } from "./layerGroups";
import { composeStudioField, createDocumentFromTemplate, createShapeLayer, getBuiltInShapeMesh, nextLayerId } from "./studioEngine";
import { placedInstances, placeModelLayersMm } from "./stereoProjector";

const layers = [
  createShapeLayer("star", { angleDeg: 20, radiusMm: 35, rotationDeg: 15, symmetryMode: "mirrorX" }),
  createShapeLayer("heart", { angleDeg: 40, radiusMm: 48, rotationDeg: -28 }),
];
const ids = new Set(layers.map(l => l.id));
const groupId = nextLayerId();
const grouped = setGroup(layers, ids, { groupId, groupRepeatCount: 4, groupSpacing: 0.5 });

test("a group rotates the entire local pattern, including independent mirrored copies", () => {
  expect(canGroup(layers)).toBe(true);
  expect(canGroup(grouped)).toBe(false);
  expect(canGroup([layers[0], { ...layers[1], fillMode: "cover" }])).toBe(false);
  const a = placedInstances(grouped[0]);
  const b = placedInstances(grouped[1]);
  expect(a.map(i => i.angleDeg)).toEqual([20, 160, 65, 205, 110, 250, 155, 295]);
  expect(b.map(i => i.angleDeg)).toEqual([40, 85, 130, 175]);
  expect(a[3]).toMatchObject({ rotationDeg: -15, mirrorX: true });
  expect(b[3].rotationDeg).toBe(-28);
  expect(setGroup(grouped, ids)).toEqual(layers);
  expect(normalizeGroups([grouped[0]])).toEqual([layers[0]]);
});

test("bounded group metadata survives JSON and duplicate angular placements collapse", () => {
  expect(groupFields({ groupId: groupId.toLowerCase(), groupRepeatCount: 99, groupSpacing: -1 }))
    .toEqual({ groupId, groupRepeatCount: 16, groupSpacing: 0.15 });
  expect(normalizeGroups(JSON.parse(JSON.stringify(grouped)))).toEqual(grouped);
  expect(placedInstances({ ...grouped[0], symmetryMode: "radial", repeatCount: 4, groupSpacing: 1 })).toHaveLength(4);
  expect(placedInstances({ ...grouped[0], fillMode: "cover" })).toHaveLength(1);
});

test("the optical projector rotates positions and normals by the group step without changing depth", () => {
  const doc = { ...createDocumentFromTemplate("blank"), layers: setGroup(layers, ids, { groupId, groupRepeatCount: 4 }) };
  const meshes = placeModelLayersMm(doc, l => getBuiltInShapeMesh(l.modelId!));
  expect(meshes).toHaveLength(12);
  for (const [seed, copy] of [[0, 2], [1, 3], [8, 9]]) {
    for (const key of ["triPositions", "triNormals"] as const) {
      const a = meshes[seed][key], b = meshes[copy][key];
      expect(b[0]).toBeCloseTo(-a[1], 4);
      expect(b[1]).toBeCloseTo(a[0], 4);
      expect(b[2]).toBeCloseTo(a[2], 4);
    }
    expect(meshes[copy].instanceAxis).toBeDefined();
  }
});

test("the encoded 2D field rotates asymmetric image texels with the group", () => {
  const image = { ...grouped[1], kind: "design2D" as const, groupRepeatCount: 2, groupSpacing: 1,
    imageAlpha: new Uint8Array([255, 0]), imageLuma: new Uint8Array([255, 0]), imageWidth: 2, imageHeight: 1,
    radiusMm: 40, angleDeg: 90, rotationDeg: 0 };
  const doc = { ...createDocumentFromTemplate("blank"), layers: [image, { ...grouped[0], isVisible: false }] };
  const field = composeStudioField(doc, { radialBins: 64, angularBins: 360 });
  const offset = Math.floor((40 - 24) / 34 * 64) * 360;
  expect(field.field[offset + 94]).toBeGreaterThan(0);
  expect(field.field[offset + 274]).toBeGreaterThan(0);
  expect(field.field[offset + 266]).toBe(0);
});

test("duplicating a whole group creates an independent array, partial copies are ungrouped", () => {
  const copies = duplicateMembers(grouped, ids, nextLayerId);
  expect(copies[0].groupId).not.toBe(groupId);
  expect(copies[0].groupId).toBe(copies[1].groupId);
  expect(copies[0].groupRepeatCount).toBe(4);
  expect(copies[1].groupSpacing).toBe(0.5);
  expect(copies[0].angleDeg).toBe(50);
  expect(copies[0].id).not.toBe(grouped[0].id);
  const larger = [...grouped, { ...grouped[0], id: nextLayerId() }];
  expect(duplicateMembers(larger, ids, nextLayerId).every(layer => !layer.groupId)).toBe(true);
});
