import { expect, test } from "vitest";
import { edgeCorrection, expectedDrive, profileKey, readProfile, saveProfile } from "./driveProfiles";

const drive = { isVirtual: false, vendor: "PIONEER", product: "BDR-UD03", revision: "1.11" };
const disc = { ready: true, isBlank: true, profile: 0x41, detectedFormat: "bdr", mediaId: "CMCMAG/BA5/0",
  vendor: "Pioneer", product: " BDR-UD03 ", revision: "1.11", maxWriteSpeedX: 6 } as const;
const key = profileKey(drive, disc, "x2")!;

test("drive profiles require the exact hardware, firmware, media, and fixed speed", () => {
  expect(expectedDrive(key)).toEqual(["PIONEER", "BDR-UD03", "1.11", "CMCMAG/BA5/0", "x2"]);
  expect(profileKey({ ...drive, vendor: " Pioneer " }, { ...disc, mediaId: " cmcmag/ba5/0 " }, "x2")).toBe(key);
  expect(profileKey({ ...drive, revision: "1.12" }, disc, "x2")).toBeNull();
  expect(profileKey({ ...drive, revision: "1.12" }, { ...disc, revision: "1.12" }, "x2")).not.toBe(key);
  expect(profileKey(drive, { ...disc, mediaId: "CMCMAG BA5" }, "x2")).not.toBe(key);
  expect(profileKey(drive, disc, "x4")).not.toBe(key);
  for (const speed of ["max", "x8"] as const) expect(profileKey(drive, disc, speed)).toBeNull();
  for (const revision of ["", "UNKNOWN", "N/A", "-"]) expect(profileKey({ ...drive, revision }, disc, "x2")).toBeNull();
  expect(profileKey({ ...drive, isVirtual: true }, disc, "x2")).toBeNull();
  for (const replacement of [{ ready: false }, { isBlank: false }, { mediaId: null }, { profile: 9 },
    { detectedFormat: "dvdr" as const }, { product: "BP71N" }]) {
    expect(profileKey(drive, { ...disc, ...replacement }, "x2")).toBeNull();
  }
});

test("only explicit visual verification enables a saved profile, and forgetting restores the project", () => {
  const values = new Map<string, string>();
  const store = { getItem: (k: string) => values.get(k) ?? null, setItem: (k: string, v: string) => values.set(k, v) };
  const settings = { mediaPreset: "cmcmagBA5", spiralShearTrimDeg: -6 } as const;
  expect(() => saveProfile(store, key, settings, false)).toThrow();
  expect(readProfile(store, key)).toBeNull();
  saveProfile(store, key, settings, true);
  expect(readProfile(store, key)).toEqual({ key, ...settings });
  const other = profileKey(drive, disc, "x4")!;
  values.set(other, values.get(key)!);
  expect(readProfile(store, other)).toBeNull();
  values.delete(key);
  expect(readProfile(store, key)).toBeNull();
  for (const bad of [false, null, {}, { ...settings, key, visible: false },
    { ...settings, key, visible: true, spiralShearTrimDeg: 90 }, { ...settings, key, visible: true, mediaPreset: "dvdR47" }]) {
    values.set(key, JSON.stringify(bad));
    expect(readProfile(store, key)).toBeNull();
  }
});

test("the measured edge correction only applies to the matching full stereo setup", () => {
  const hardware = {vendor: "HL-DT-ST", product: "BD-RE  BP71N", revision: "1.03", isVirtual:false};
  const medium = {...disc, ...hardware, mediaId:"CMCMAG BA5"};
  const input = {mediaPreset:"cmcmagBA5", spiralShearTrimDeg:0} as const;
  const exact = profileKey(hardware, medium, "x2");
  expect(edgeCorrection(exact, input, true)?.spiralShearTrimDeg).toBe(-10);
  expect(edgeCorrection(exact, input, false)).toBeNull();
  expect(edgeCorrection(exact, {...input,spiralShearTrimDeg:-3}, true)).toBeNull();
  for (const mismatch of [{product:"BP71N2"}, {vendor:"OTHER"}, {revision:"1.04"}, {mediaId:"VERBAT IMf"}]) {
    expect(edgeCorrection(profileKey({...hardware,...mismatch},{...medium,...mismatch},"x2"), input,true)).toBeNull();
  }
  expect(edgeCorrection(profileKey(hardware, medium, "x4"), input,true)).toBeNull();
  expect(input.spiralShearTrimDeg).toBe(0);
});

test("a wide correction requires the exact visually confirmed trim", () => {
  const values = new Map<string, string>();
  const store = { getItem: (k: string) => values.get(k) ?? null, setItem: (k: string, v: string) => values.set(k, v) };
  const settings = { mediaPreset: "cmcmagBA5", spiralShearTrimDeg: -56 } as const;
  expect(() => saveProfile(store, key, settings, false, -56)).toThrow();
  for (const trim of [undefined, -55, -56.5, 0, 61]) {
    expect(() => saveProfile(store, key, settings, true, trim)).toThrow();
  }
  expect(() => saveProfile(store, key, { ...settings, spiralShearTrimDeg: 61 }, true, 61)).toThrow();
  expect(values.size).toBe(0);
  const trial = { ...settings, key, photoTrial: true } as const;
  saveProfile(store, key, trial, true, -56);
  expect(JSON.parse(values.get(key)!)).not.toHaveProperty("photoTrial");
  expect(readProfile(store, key)).toEqual({ key, ...settings });
  expect(readProfile(store, profileKey(drive, disc, "x4")!)).toBeNull();
  const saved = JSON.parse(values.get(key)!);
  for (const verificationTrim of [-55, -70, null, undefined]) {
    store.setItem(key, JSON.stringify({ ...saved, verificationTrim }));
    expect(readProfile(store, key)).toBeNull();
  }
});

test.each(["verbatIMeBX6A031", "23.985465,57.972866"] as const)("manual stock %s requires explicit project selection", mediaPreset => {
  let data = "";
  saveProfile({ setItem: (_, value) => { data = value; } }, key, { mediaPreset, spiralShearTrimDeg: 0 }, true);
  const store = { getItem: () => data };
  expect(readProfile(store, key)).toBeNull();
  expect(readProfile(store, key, "verbatimHTL")).toBeNull();
  expect(readProfile(store, key, mediaPreset)?.mediaPreset).toBe(mediaPreset);
  saveProfile({ setItem: (_, value) => { data = value; } }, key, { mediaPreset: "cmcmagBA5", spiralShearTrimDeg: 0 }, true);
  expect(readProfile(store, key, mediaPreset)).toBeNull();
});
