import assert from "node:assert/strict";
import { test } from "vitest";
import { CD_GEOMETRY } from "@holodisc/optical/cd";
import { generateIsoClustersAsync, mediaFromBytes, planIso } from "@holodisc/optical/isoWriter";
import { sampleField } from "@holodisc/optical/multiview";
import { createDocumentFromMacosTemplate } from "./starterTemplates";
import { createExtendedShapeLayer } from "./opticalParity";
import { composeStudioField } from "./studioEngine";
import { burnPreviewLayout, generateBrowserIsoClusters, studioTargetClusters } from "./studioIso";

test("the CD calibration template gives each new layer a version 4 UUID", () => {
  const first = createDocumentFromMacosTemplate("cdRWCalibrationSpoke").layers[0].id;
  const second = createDocumentFromMacosTemplate("cdRWCalibrationSpoke").layers[0].id;
  const uuidV4 = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
  assert.match(first, uuidV4);
  assert.match(second, uuidV4);
  assert.notEqual(first, second);
});

test("the CD calibration template renders its 35–45 mm custom mesh at 0.6 mm wide", () => {
  const doc = createDocumentFromMacosTemplate("cdRWCalibrationSpoke");
  const [layer] = doc.layers;
  const mesh = layer.customMesh;
  assert.ok(mesh);
  assert.equal(createExtendedShapeLayer("cube", { customMesh: mesh }).customMesh, mesh);

  const x = mesh.positions.filter((_, index) => index % 3 === 0);
  const y = mesh.positions.filter((_, index) => index % 3 === 1);
  assert.ok(Math.abs((Math.max(...x) - Math.min(...x)) * layer.scale - 0.6) < 1e-6);
  assert.equal(layer.radiusMm + Math.min(...y) * layer.scale, 35);
  assert.equal(layer.radiusMm + Math.max(...y) * layer.scale, 45);

  const field = composeStudioField(doc, { radialBins: 340, angularBins: 2400 });
  const center = Math.PI / 2;
  assert.equal(sampleField(field, 34.9, center), 0);
  assert.ok(sampleField(field, 35.1, center) > 0);
  assert.ok(sampleField(field, 44.9, center) > 0);
  assert.equal(sampleField(field, 45.1, center), 0);
  const angleStep = 2 * Math.PI / field.angularBins;
  let litBins = 0;
  for (let bin = -10; bin <= 10; bin++) {
    if (sampleField(field, 40, center + (bin + 0.5) * angleStep) > 0) litBins++;
  }
  assert.ok(Math.abs(litBins * angleStep * 40 - 0.6) <= angleStep * 40);
});

test("browser export encodes the calibration spokes across the planned CD band", async () => {
  const doc = createDocumentFromMacosTemplate("cdRWCalibrationSpoke");
  const fieldOptions = { radialBins: 240, angularBins: 960 };
  const field = composeStudioField(doc, fieldOptions);
  const isoOptions = {
    mode: "hologram" as const,
    format: doc.format,
    volumeId: doc.title,
    clusters: studioTargetClusters(doc),
    createdAt: new Date("2026-01-01T00:00:00Z"),
  };
  const plan = planIso(isoOptions);
  let emptyPayload: Uint8Array | undefined;
  for await (const chunk of generateIsoClustersAsync({
    ...isoOptions,
    field: composeStudioField({ ...doc, layers: [] }, fieldOptions),
    radialMapping: "physical",
  })) {
    if (chunk.kind === "hologram") {
      // An empty CD field produces the same dark payload in every data cluster.
      emptyPayload = chunk.bytes;
      break;
    }
  }
  assert.ok(emptyPayload);

  let firstChanged = -1;
  let lastChanged = -1;
  let count = 0;
  for await (const chunk of generateBrowserIsoClusters(doc, plan.clusters, { field, createdAt: isoOptions.createdAt })) {
    if (chunk.kind === "hologram" && Buffer.compare(chunk.bytes, emptyPayload) !== 0) {
      if (firstChanged === -1) firstChanged = chunk.clusterIndex;
      lastChanged = chunk.clusterIndex;
    }
    count++;
  }
  assert.equal(count, plan.clusters);
  assert.ok(firstChanged >= 0);
  assert.ok(Math.abs(CD_GEOMETRY.radiusAfterClusters(firstChanged) - 35) < 0.15);
  assert.ok(Math.abs(CD_GEOMETRY.radiusAfterClusters(lastChanged + 1) - 45) < 0.15);
  assert.ok(CD_GEOMETRY.radiusAfterClusters(count) >= 45);
}, 30_000);

test("the burn window fits the entire design inside each planned material and span", () => {
  const doc = createDocumentFromMacosTemplate("cdRWCalibrationSpoke");
  doc.layers = [];
  doc.smartTrimOuterBlank = false;
  const field = composeStudioField(doc, { radialBins: 64, angularBins: 128 });
  const original = [field.rMinMm, field.rMaxMm];
  for (const format of ["bdr", "dvdr", "cdr700"] as const) {
    for (const span of ["lab", "quickRing", "halfDisc", "full"] as const) {
      const project = { ...doc, format, span };
      const plan = planIso({ mode: "hologram", format, clusters: studioTargetClusters(project) });
      const preview = burnPreviewLayout(project, field, plan);
      assert.deepEqual([preview.field.rMinMm, preview.field.rMaxMm], plan.coveredRadiusMm);
      assert.equal(preview.field.field, field.field);
      assert.equal(preview.field.depthMap, field.depthMap);
      assert.equal(preview.mediaBandMm, null);
      if (span === "quickRing") {
        // A feature at 50 mm used to be clipped. Its projected position is inside the short ring.
        const position = preview.field.rMinMm + (50 - field.rMinMm) /
          (field.rMaxMm - field.rMinMm) * (preview.field.rMaxMm - preview.field.rMinMm);
        assert.ok(position > plan.coveredRadiusMm[0] && position < plan.coveredRadiusMm[1]);
      }
    }
  }
  assert.deepEqual([field.rMinMm, field.rMaxMm], original);
  assert.equal(burnPreviewLayout(doc, field, null).field, field);
});

test("trimmed artwork and visible CD calibration spokes keep physical positions", () => {
  const doc = createDocumentFromMacosTemplate("cdRWCalibrationSpoke");
  const field = composeStudioField(doc, { radialBins: 64, angularBins: 128 });
  const cd = planIso({ mode: "hologram", format: doc.format, clusters: studioTargetClusters(doc) });
  assert.equal(burnPreviewLayout(doc, field, cd).field, field);
  for (const layer of doc.layers) layer.isVisible = false;
  assert.equal(burnPreviewLayout(doc, field, cd).field.rMaxMm, cd.coveredRadiusMm[1]);
  const trimmed = { ...doc, format: "bdr" as const, span: "full" as const, smartTrimOuterBlank: true };
  const shorter = planIso({ mode: "hologram", format: "bdr", clusters: 100_000 });
  assert.equal(burnPreviewLayout(trimmed, field, shorter).field, field);
  assert.equal(burnPreviewLayout({ ...trimmed, span: "quickRing" }, field, shorter).field.rMaxMm,
    shorter.coveredRadiusMm[1]);
});

test("file bands stay at physical radii for streamed and in-memory images", () => {
  const doc = { ...createDocumentFromMacosTemplate("cdRWCalibrationSpoke"), format: "bdr" as const,
    span: "quickRing" as const, smartTrimOuterBlank: false };
  const field = composeStudioField(doc, { radialBins: 64, angularBins: 128 });
  const options = { mode: "hologram" as const, format: doc.format, clusters: studioTargetClusters(doc) };
  const streamed = planIso(options);
  for (const mediaPosition of ["inner", "outer"] as const) {
    const mixed = planIso({ ...options, mediaPosition, media: [mediaFromBytes("TRACK.BIN", new Uint8Array(4 * 65536))] });
    assert.ok(mixed.mediaRegion);
    const band = [mixed.mediaRegion.rStartMm, mixed.mediaRegion.rEndMm];
    const native = burnPreviewLayout(doc, field, streamed, mixed);
    const memory = burnPreviewLayout(doc, field, mixed);
    assert.deepEqual(native.mediaBandMm, band);
    assert.deepEqual(memory.mediaBandMm, band);
    assert.deepEqual([native.field.rMinMm, native.field.rMaxMm], streamed.coveredRadiusMm);
    assert.deepEqual([memory.field.rMinMm, memory.field.rMaxMm],
      [mixed.hologramRegion.rStartMm, mixed.hologramRegion.rEndMm]);
    assert.equal(mediaPosition === "inner" ? memory.field.rMinMm : memory.field.rMaxMm,
      mediaPosition === "inner" ? band[1] : band[0]);
  }
});
