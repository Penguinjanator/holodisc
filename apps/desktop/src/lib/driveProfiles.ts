import { parseStock } from "@holodisc/optical/bdStock";
import type { BurnSpeed, DiscProbe, OpticalDrive } from "../tauriBridge";
import type { MediaPreset } from "./studioTypes";

type Hardware = Pick<OpticalDrive, "vendor" | "product" | "revision" | "isVirtual">;
type Medium = Pick<DiscProbe, "ready" | "isBlank" | "profile" | "detectedFormat" | "mediaId" | "vendor" | "product" | "revision" | "maxWriteSpeedX">;
type Settings = { mediaPreset: MediaPreset; spiralShearTrimDeg: number };
export type DriveProfile = Settings & { key: string; photoTrial?: true };
const prefix = import.meta.env.MODE === "nightly"
  ? "org.holodisc.nightly.visible.v1." : "org.holodisc.visible.v1.";
// Only keys created by profileKey are passed to the native burn session.
export function expectedDrive(key?: string | null): [string, string, string, string, BurnSpeed] | undefined {
  if (!key) return undefined;
  return JSON.parse(key.slice(prefix.length));
}

const normalize = (value?: string | null) => value?.trim().toUpperCase() ?? "";

// Separate records let two windows update different drives without losing each other's profiles.
export function profileKey(drive: Hardware | undefined, probe: Medium | null, speed: BurnSpeed): string | null {
  if (!drive || drive.isVirtual || !probe?.ready || !probe.isBlank || probe.profile !== 0x41 ||
      probe.detectedFormat !== "bdr" || !["x2", "x4", "x6", "x8"].includes(speed)) return null;
  if (probe.maxWriteSpeedX && Number(speed.slice(1)) > probe.maxWriteSpeedX) return null;
  const fields = [drive.vendor, drive.product, drive.revision, probe.mediaId].map(normalize);
  if (fields.some((s) => !s || s.length > 128 || ["UNKNOWN", "N/A", "-", "NONE"].includes(s)) ||
      fields[0] !== normalize(probe.vendor) || fields[1] !== normalize(probe.product) || fields[2] !== normalize(probe.revision)) return null;
  return prefix + JSON.stringify([...fields, speed]);
}

export function isBdPreset(value: unknown): value is Exclude<MediaPreset, "cdR700" | "dvdR47"> {
  if (typeof value !== "string" || value === "standard") return false;
  if (value === "sonyBD") return true;
  try { return parseStock(value) === value; } catch { return false; }
}

export function manualStock(value?: MediaPreset) {
  return value === "verbatIMeBX6A031" || !!value?.includes(",");
}

export function validSettings(settings: Settings, verificationTrim?: number): boolean {
  return isBdPreset(settings.mediaPreset)
    && Number.isFinite(settings.spiralShearTrimDeg)
    && (verificationTrim === undefined
      ? Math.abs(settings.spiralShearTrimDeg) <= 45
      : Number.isInteger(verificationTrim) && Math.abs(verificationTrim) <= 60 &&
        verificationTrim === settings.spiralShearTrimDeg);
}

export function readProfile(store: Pick<Storage, "getItem">, key: string, stock?: MediaPreset): DriveProfile | null {
  try {
    const record = JSON.parse(store.getItem(key) ?? "null");
    if (record?.visible !== true || record.key !== key || !validSettings(record, record.verificationTrim)) return null;
    // A media ID can span several manufacturing batches. Require an explicit project match.
    if (stock !== record.mediaPreset && (manualStock(stock) || manualStock(record.mediaPreset))) return null;
    return { key, mediaPreset: record.mediaPreset, spiralShearTrimDeg: record.spiralShearTrimDeg };
  } catch {
    return null;
  }
}

// A queued copy can precede disc insertion. Keep only the profiles for its
// writer and speed. Submission still requires an exact profileKey match.
export function snapshotDriveProfiles(drive: Hardware, speed: BurnSpeed, stock: MediaPreset) {
  const profiles = new Map<string, DriveProfile>();
  const writer = [drive.vendor, drive.product, drive.revision].map(normalize);
  try {
    for (let i = 0; i < localStorage.length; i++) {
      const key = localStorage.key(i);
      if (!key?.startsWith(prefix)) continue;
      let fields;
      try { fields = expectedDrive(key); } catch { continue; }
      if (!Array.isArray(fields) || fields[4] !== speed || writer.some((part, j) => fields[j] !== part)) continue;
      const profile = readProfile(localStorage, key, stock);
      if (profile) profiles.set(key, profile);
    }
  } catch { /* Storage unavailable. Use project settings. */ }
  return profiles;
}

export function saveProfile(store: Pick<Storage, "setItem">, key: string, settings: Settings, visible: boolean, verificationTrim?: number) {
  if (!visible || !validSettings(settings, verificationTrim)) throw new Error("Unconfirmed calibration");
  store.setItem(key, JSON.stringify({
    key, visible, verificationTrim, mediaPreset: settings.mediaPreset, spiralShearTrimDeg: settings.spiralShearTrimDeg,
  }));
}

// Fit to the outer straight edges of the 2× solid-pane test. Never persist an
// inferred value or transfer it to another firmware, medium or write strategy.
export function edgeCorrection(key: string | null, settings: Settings, fullStereo: boolean): DriveProfile | null {
  if (!key || !fullStereo || settings.mediaPreset !== "cmcmagBA5" || settings.spiralShearTrimDeg !== 0) return null;
  const [vendor, product, revision, mid, speed] = expectedDrive(key)!;
  if (vendor !== "HL-DT-ST" || !/^(?:BD-RE +)?BP71N$/.test(product) ||
      revision !== "1.03" || mid !== "CMCMAG BA5" || speed !== "x2") return null;
  return { key, mediaPreset: "cmcmagBA5", spiralShearTrimDeg: -10 };
}
