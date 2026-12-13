import assert from "node:assert/strict";
import { test } from "vitest";
import { CD_GEOMETRY } from "@holodisc/optical/cd";
import { generateIsoClustersAsync, planIso } from "@holodisc/optical/isoWriter";
import { sampleField } from "@holodisc/optical/multiview";
import { createDocumentFromMacosTemplate } from "./starterTemplates";
import { createExtendedShapeLayer } from "./opticalParity";
import { composeStudioField } from "./studioEngine";
import { generateBrowserIsoClusters, studioTargetClusters } from "./studioIso";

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
