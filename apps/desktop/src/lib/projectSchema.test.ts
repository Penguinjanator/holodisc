import { existsSync, readFileSync } from "node:fs";
import Ajv2020 from "ajv/dist/2020.js";
import { expect, test } from "vitest";
import { parseStereoViewPreset, serializeStereoViewPreset } from "./studioTypes";
import type { HoloDiscProjectPayload } from "../tauriBridge";

const schemaName = "core/schema/holodisc-project.v1.schema.json";
const monorepoSchema = new URL(`../../../${schemaName}`, import.meta.url);
const schemaPath = existsSync(monorepoSchema)
  ? monorepoSchema
  : new URL(`../../../../${schemaName}`, import.meta.url);
const validate = new Ajv2020().compile(JSON.parse(readFileSync(schemaPath, "utf8")));

const trackProject: HoloDiscProjectPayload = {
  schemaVersion: 1,
  title: "CD-R calibration",
  discFormat: "cdr700",
  mediaPreset: "cdR700",
  renderStyle: "flat2D",
  discSpan: "track",
  lightElevationDeg: 35,
  views: 1,
  layers: [{ id: "calibration-spoke", name: "Spoke", kind: "shape", isVisible: true }],
};

test.each(["track", "band"] as const)("the project schema accepts a cdr700 %s project", (discSpan) => {
  const project: HoloDiscProjectPayload = { ...trackProject, discSpan };
  expect(validate(project), JSON.stringify(validate.errors)).toBe(true);
});

test("the project schema still rejects an unknown CD span", () => {
  expect(validate({ ...trackProject, discSpan: "unknown" })).toBe(false);
  expect(validate.errors?.[0]?.instancePath).toBe("/discSpan");
});

test("radial groups use portable IDs and bounded transforms", () => {
  const group = { groupId: "674941af-55c9-470d-97bb-c6f7417a7c7f", groupRepeatCount: 16, groupSpacing: 0.15 };
  const grouped = (fields: object) => ({ ...trackProject, layers: ["a", "b"].map(id =>
    ({ ...trackProject.layers[0], ...group, ...fields, id })) });
  expect(validate(grouped({}))).toBe(true);
  for (const fields of [{ groupId: "bad" }, { groupRepeatCount: 17 }, { groupRepeatCount: 0 }, { groupSpacing: 1.1 }]) {
    expect(validate(grouped(fields))).toBe(false);
  }
});

const stereoProject = {
  ...trackProject,
  discFormat: "bdr25",
  mediaPreset: "cmcmagBA5",
  renderStyle: "stereoParallax3D",
  views: 8,
};

test.each([
  "continuousFullBand8", "ultraBrightPair", "balancedStereo4", "narrowband8", "narrowband532",
] as const)("desktop reads %s and writes its canonical project value", stereoViewPreset => {
  expect(validate({ ...stereoProject, stereoViewPreset }), JSON.stringify(validate.errors)).toBe(true);
  const preset = parseStereoViewPreset(stereoViewPreset);
  expect(preset).toBe(stereoViewPreset === "narrowband8" ? "narrowband532" : stereoViewPreset);
  expect(serializeStereoViewPreset(preset!)).toBe(stereoViewPreset === "narrowband532" ? "narrowband8" : stereoViewPreset);
});

test("unknown stereo presets are rejected and a missing preset stays unset", () => {
  expect(parseStereoViewPreset("unknown")).toBeUndefined();
  expect(validate({ ...stereoProject, stereoViewPreset: "unknown" })).toBe(false);
  expect(validate.errors?.[0]?.instancePath).toBe("/stereoViewPreset");
  expect(validate({ ...stereoProject, stereoViewPreset: null })).toBe(true);
  expect(parseStereoViewPreset(null)).toBeUndefined();
});
