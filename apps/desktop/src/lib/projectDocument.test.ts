import { describe, expect, it, vi } from "vitest";
import type { HoloDiscLayerPayload, HoloDiscProjectPayload } from "../tauriBridge";
import { documentHistory, newHistory } from "./documentHistory";
import { placeModelLayersMm } from "./stereoProjector";
import { animationFrameCount, animationFrameDocument } from "./opticalParity";
import { attachFrames, decodeBitmap, encodeBitmap } from "./projectArtwork";
import { restoreDocument, serializeDocument } from "./projectDocument";
import * as engine from "./studioEngine";

const model = {
  id: "m", name: "Link", kind: "model3D", isVisible: true,
  meshSpace: "project" as const,
  objText: "v 0.000002 0 0\nv 1 0 0\nv 0 1 0\nvn 0 0 1\nvn 1 0 0\nvn 0 1 0\nf 1 2 3",
};
function project(...layers: HoloDiscLayerPayload[]): HoloDiscProjectPayload {
  return {
    title: "Optics", schemaVersion: 1, renderStyle: "stereoParallax3D", mediaPreset: "cmcmagBA5",
    discFormat: "bdr25", discSpan: "full", views: 8, lightElevationDeg: 35, layers,
  };
}
const pixels = {
  width: 3, height: 2, luma: Uint8Array.of(1, 2, 3, 4, 5, 6), alpha: Uint8Array.of(7, 8, 9, 10, 11, 12),
};
const original = Buffer.from([72, 68, 66, 49, 3, 0, 0, 0, 2, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]);
const relief = {
  threshold: 0.07, invert: false, reliefHeight: 0.31, resolution: 133, softness: 0.14, baseThickness: 0.05,
};
const image = {
  id: "p", name: "Map", kind: "design2D", isVisible: true,
  bitmap: "assets/sample.bin", bitmapData: original.toString("base64"), scale: 10, depthScale: 2, relief,
};

describe("portable artwork", () => {
  it("uses the supplied model and keeps its exact representation, placement and vertex normals", async () => {
    const source = project({ ...model, radiusMm: 32, angleDeg: 88, isVisible: false });
    const doc = await restoreDocument(source, true);
    expect(doc.layers[0].customMesh?.normals).toEqual(Float32Array.of(0,0,1,1,0,0,0,1,0));
    expect(doc.layers[0].modelId).toBeUndefined();
    const saved = serializeDocument(doc);
    expect(saved.layers[0].meshSpace).toBe("project");
    expect((await restoreDocument(saved, false)).layers[0].customMesh).toEqual(doc.layers[0].customMesh);
    expect(doc.smartTrimOuterBlank).toBe(true);
    const shape = await restoreDocument(project({ ...model, objText: undefined, modelId: "cube" }), false);
    expect(serializeDocument(shape).layers[0].objText).toContain("f ");
  });

  it("preserves a 20 mm Mac ring model through repeated edits, saves and reloads", async () => {
    const cube = ["v -1 -1 -1", "v 1 -1 -1", "v 1 1 -1", "v -1 1 -1",
      "v -1 -1 1", "v 1 -1 1", "v 1 1 1", "v -1 1 1",
      "f 1 2 3 4", "f 5 6 7 8", "f 1 2 6 5", "f 2 3 7 6", "f 3 4 8 7", "f 4 1 5 8"].join("\n");
    let file = project({ ...model, meshSpace: undefined, mesh: "assets/mac.bin", objText: cube, scale: 10, angleDeg: 90 });
    for (let n = 0; n < 3; n++) {
      const doc = await restoreDocument(file, false);
      const positions = placeModelLayersMm(doc, l => l.customMesh!)[0].triPositions;
      for (let axis = 0; axis < 3; axis++) {
        const values = positions.filter((_, i) => i % 3 === axis);
        expect(Math.max(...values) - Math.min(...values)).toBeCloseTo(20);
      }
      doc.title += "!";
      file = serializeDocument(doc);
    }
  });

  it("retains signed zero and tiny normals in unchanged HDM1 geometry", async () => {
    const objText = "v -0 1 0\nv 1 0 0\nv 0 0 1\nvn 0 0 -0\nvn 1 0.000000129 0\nvn 0 1 0\nf 1 2 3";
    const doc = await restoreDocument(project({ ...model, objText }), true);
    const saved = serializeDocument(doc);
    const copy = await restoreDocument(saved, true);
    expect(Object.is(copy.layers[0].customMesh!.positions[0], -0)).toBe(true);
    expect(Object.is(copy.layers[0].customMesh!.normals![2], -0)).toBe(true);
    expect(copy.layers[0].customMesh).toEqual(doc.layers[0].customMesh);
  });

  it("fits raw OBJ once, preserving the Studio mesh even when old OBJ text is also present", async () => {
    const text = "v 400 20 0\nv 500 20 0\nv 400 120 0\nf 1 2 3";
    const imported = engine.parseMeshFile("art.obj", new TextEncoder().encode(text).buffer);
    expect(imported.objText).not.toContain("400");
    const file = project({ ...model, meshSpace: "source", objText: text, mesh: "assets/legacy.hdm1" });
    const doc = await restoreDocument(file, false);
    expect(doc.layers[0].customMesh!.positions).toEqual(imported.mesh.positions);
    doc.layers[0].objText = text;
    const saved = serializeDocument(doc);
    expect(saved.layers[0].objText).toBe(imported.objText);
    expect((await restoreDocument(saved, true)).layers[0].customMesh!.positions).toEqual(imported.mesh.positions);
  });

  it.each(["extrude3D", "photoDepth"] as const)("keeps %s settings with the baked mesh", async image3DMode => {
    const settings = { image3DMode, imageDataUrl: "data:image/jpeg;base64,AABB", cutoutDataUrl: "data:image/png;base64,ABCD",
      cutoutBackend: "biRefNetLite" as const, extrudeBevel: 0.045, extrudeThickness: 0.4 };
    const saved = serializeDocument(await restoreDocument(project({ ...model, ...settings }), true));
    expect((await restoreDocument(saved, false)).layers[0]).toMatchObject(settings);
    await expect(restoreDocument(project({ ...model, ...settings, extrudeBevel: -3 }), true)).rejects.toThrow("Link");
    await expect(restoreDocument(project({ ...model, ...settings, cutoutDataUrl: "file:///test" }), true)).rejects.toThrow("Link");
  });

  it("refuses incomplete and incompatible project files", async () => {
    await expect(restoreDocument({ ...project(model), schemaVersion: 2 }, false)).rejects.toThrow("format");
    await expect(restoreDocument({ ...project(model), layers: undefined! }, false)).rejects.toThrow("layers");
  });

  it.each([
    { kind: "model3D", mesh: "assets/absent.bin", modelId: "star" },
    { kind: "model3D", objText: "no mesh" },
    { kind: "model3D", objText: model.objText.replace("vn 1", "vn NaN") },
    { kind: "model3D", objText: model.objText.replace("1 2 3", "1 2 3x") },
    { kind: "model3D", objText: model.objText + "\nf 1 2" },
    { kind: "model3D", objText: "v 0 0 NaN" },
    { kind: "shape", modelId: "unknown" },
    { kind: "curvedText3D" }, { kind: "alien" }, { kind: "design2D" },
    { kind: "design2D", imageDataUrl: "file:///unrelated.png" },
    { kind: "design2D", bitmap: "assets/missing.bin", imageDataUrl: "data:image/png;base64,abc" },
  ])("rejects a damaged second layer instead of substituting a shape or dropping content %j", async fields => {
    const before = project(model, { id: "b", name: "Broken", isVisible: false, ...fields });
    const unchanged = structuredClone(before);
    await expect(restoreDocument(before, false)).rejects.toThrow("Broken");
    expect(before).toEqual(unchanged);
  });

  it("rejects duplicate IDs, missing external files and unrenderable mesh saves", async () => {
    await expect(restoreDocument(project(model, model), false)).rejects.toThrow("layer ID");
    await expect(restoreDocument({ ...project(model), media: [{ path: "/Users/guest/photo" }] }, true))
      .rejects.toThrow(/files/);
    const doc = await restoreDocument(project(model), true);
    doc.layers[0].objText = undefined;
    doc.layers[0].customMesh = undefined;
    expect(() => serializeDocument(doc)).toThrow("Link");
  });

  it("matches the Swift HDB1 fixture without any color conversion", () => {
    expect(encodeBitmap(pixels, "Map")).toBe(image.bitmapData);
    expect(decodeBitmap(image.bitmapData, "Map")).toEqual(pixels);
    for (const bad of [original.subarray(0, 20), Buffer.concat([original, Buffer.of(0)]),
      Buffer.alloc(24), Buffer.concat([Buffer.from("HDB1"), Buffer.alloc(20, 255)])]) {
      expect(() => decodeBitmap(bad.toString("base64"), "Map")).toThrow("Map");
    }
    expect(() => encodeBitmap({ ...pixels, width: 0 }, "Map")).toThrow("Map");
  });

  it.each([false, true])("preserves normalized Mac relief, polarity %s, and untouched image bytes", async invert => {
    const current = { ...image, relief: { ...relief, invert } };
    const doc = await restoreDocument(project(current), false);
    const layer = doc.layers[0];
    expect(layer.imageInvert).toBe(!invert);
    expect(layer.imageReliefHeightMm).toBeCloseTo(3.1);
    expect(layer.imageLuma).toEqual(pixels.luma);
    expect(layer.imageAlpha).toEqual(pixels.alpha);
    const saved = serializeDocument(doc).layers[0];
    expect(saved.relief).toEqual(current.relief);
    expect(saved.bitmapData).toBe(current.bitmapData);
    layer.imageThreshold = 0;
    layer.imageInvert = false;
    layer.imageReliefHeightMm = 1.5;
    const edited = serializeDocument(doc);
    expect(edited.layers[0].relief).toEqual({ ...relief, invert: true, threshold: 0, reliefHeight: 0.15 });
    expect((await restoreDocument(edited, true)).layers[0]).toMatchObject({
      imageInvert: false, imageThreshold: 0, imageReliefHeightMm: 1.5,
    });
  });

  it("expands a legacy image once and fails cleanly when the old embedded image is damaged", async () => {
    const layer = { ...image, imageDataUrl: "data:image/png;base64,Zg==", bitmap: undefined, bitmapData: undefined };
    const decode = vi.spyOn(engine, "rasterizeImageDataUrl");
    try {
      decode.mockResolvedValueOnce(pixels).mockRejectedValue(new Error("broken"));
      const doc = await restoreDocument(project(layer), false);
      const next = await restoreDocument(serializeDocument(doc), false);
      expect(next.layers[0].imageLuma).toEqual(pixels.luma);
      expect(decode).toHaveBeenCalledOnce();
      await expect(restoreDocument(project(layer), true)).rejects.toThrow("Map");
    } finally { decode.mockRestore(); }
  });

  it("keeps all eight imported frames when the stored generator count is four", async () => {
    const animated = attachFrames(await restoreDocument(project(model, image), true),
      Array.from({ length: 8 }, (_, i) => ({ name: "Orbit", ...pixels, luma: Uint8Array.of(i, 2, 3, 4, 5, 6) })), image.id);
    const saved = serializeDocument(animated);
    saved.animation!.frameCount = 4;
    const doc = await restoreDocument(saved, true);
    expect(animationFrameCount(doc.animation!)).toBe(8);
    expect(animationFrameDocument(doc, doc.animation!, 7).layers[1].imageLuma![0]).toBe(7);
    expect(serializeDocument(doc).animation).toEqual(saved.animation);
    for (const type of ["edit", "update"] as const) {
      const converted = documentHistory(newHistory(doc), { type, edit: prev => ({ ...prev,
        layers: prev.layers.map(l => l.id === image.id ? { ...l, kind: "model3D" as const } : l) }) });
      expect(converted.doc.animation).toBeUndefined();
      if (type === "edit") expect(documentHistory(converted, { type: "undo" }).doc.animation).toBe(doc.animation);
    }
    saved.animation!.flipbook!.layerID = model.id;
    await expect(restoreDocument(saved, true)).rejects.toThrow("Orbit");
    doc.animation!.flipbookLayerId = model.id;
    expect(() => serializeDocument(doc)).toThrow("Orbit");
    expect(animationFrameDocument(doc, doc.animation!, 7).layers[0].kind).toBe("model3D");
  });

  it("attaches frames to one layer, reopens in order and removes or restores them with their layer", async () => {
    const doc = await restoreDocument(project(model), true);
    const frames = [{ name: "Orbit", ...pixels }, { name: "B", ...pixels, luma: Uint8Array.of(80, 2, 3, 4, 5, 6) }];
    const animated = attachFrames(doc, frames, null);
    expect(animated.layers).toHaveLength(2);
    const saved = serializeDocument(animated);
    const reopened = await restoreDocument(saved, false);
    expect(reopened.animation?.importedFrames?.[1].luma[0]).toBe(80);
    expect(serializeDocument(reopened).animation).toEqual(saved.animation);
    const frame = animationFrameDocument(reopened, reopened.animation!, 1);
    expect(frame.layers[0].kind).toBe("model3D");
    expect(frame.layers[1].imageLuma).toEqual(frames[1].luma);
    const removed = documentHistory(newHistory(reopened), { type: "edit", edit: prev => ({ ...prev, layers: prev.layers.slice(0, 1) }) });
    expect(removed.doc.animation).toBeUndefined();
    expect(documentHistory(removed, { type: "undo" }).doc.animation).toBe(reopened.animation);
    const opened = documentHistory(newHistory(reopened), { type: "open", doc });
    expect(opened.doc.animation).toBeUndefined();
    saved.animation!.flipbook!.frameData![1] = "invalid";
    await expect(restoreDocument(saved, false)).rejects.toThrow("Orbit");
  });
});

it("validates measured stock before opening and preserves Mac stock IDs on save", async () => {
  for (const mediaPreset of ["standard", "verbatIMeBX6A031", "23.985465,57.972866"] as const) {
    const doc = await restoreDocument({ ...project(model), mediaPreset }, false);
    expect(serializeDocument(doc).mediaPreset).toBe(mediaPreset);
  }
  await expect(restoreDocument({ ...project(model), mediaPreset: "23.5,58" }, false)).rejects.toThrow("disc preset");
});
